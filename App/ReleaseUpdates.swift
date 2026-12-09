import AppKit
import Observation
import VultoCore

@MainActor
@Observable
final class ReleaseUpdates {
    static let shared = ReleaseUpdates()

    struct Update {
        let version: String
        let download: URL
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let state: String
        }
    }

    private static let repository = "olucasandrade/vulto"
    private(set) var available: Update?
    private(set) var checking = false
    @ObservationIgnored private var requestedInteractively = false
    @ObservationIgnored private var monitor: Task<Void, Never>?

    func start() {
        guard monitor == nil else { return }
        monitor = Task {
            while !Task.isCancelled {
                await check(interactive: false)
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    func activate() {
        if let available {
            if !NSWorkspace.shared.open(available.download) {
                show("Couldn’t open the download", detail: "Try again from the Vulto menu.")
            }
        } else {
            Task { await check(interactive: true) }
        }
    }

    private func check(interactive: Bool) async {
        if interactive { requestedInteractively = true }
        guard !checking else { return }
        checking = true
        defer {
            requestedInteractively = false
            checking = false
        }

        do {
            let endpoint = StaticURL.make("https://api.github.com/repos/\(Self.repository)/releases/latest")
            var request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 404 {
                available = nil
            } else {
                guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
                available = Self.update(for: try JSONDecoder().decode(Release.self, from: data))
            }
            guard requestedInteractively else { return }
            if available != nil { activate() }
            else { show("Vulto is up to date", detail: "There’s no newer stable download for this build.") }
        } catch {
            if requestedInteractively { show("Couldn’t check for updates", detail: "Check your connection and try again.") }
        }
    }

    private static func update(for release: Release) -> Update? {
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? Vulto.version
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
              let current = version(installed), let latest = version(String(release.tag_name.dropFirst())),
              current.lexicographicallyPrecedes(latest)
        else { return nil }

        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let tag = release.tag_name
        let releaseVersion = String(tag.dropFirst())
        let uploaded = Set(release.assets.filter { $0.state == "uploaded" }.map(\.name))
        guard uploaded.contains("vulto-\(releaseVersion)-arm64.dmg"),
              uploaded.contains("vulto-\(releaseVersion)-x86_64.dmg")
        else { return nil }

        let download = StaticURL.make(
            "https://github.com/\(repository)/releases/download/\(tag)/vulto-\(releaseVersion)-\(architecture).dmg"
        )
        return Update(version: releaseVersion, download: download)
    }

    private static func version(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }

    private func show(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

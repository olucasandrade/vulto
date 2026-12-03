#if !VULTO_SKIP_GHOSTTY
import AppKit
import GhosttyKit
import VultoCore
import SwiftUI

@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private(set) var appearance = TerminalAppearance()
    private static let themeKey = "terminalTheme"
    private(set) var theme = GhosttyRuntime.savedTheme()
    let surfaces = NSHashTable<GhosttyTerminalSurface>.weakObjects()

    static let appearanceFile = VultoPaths.applicationSupport(home: FileManager.default.homeDirectoryForCurrentUser)
        .appendingPathComponent("GhosttyAppearance.conf")

    private init() {
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty") else { return }
        setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS,
              let config = ghostty_config_new()
        else {
            VultoLog.error("Ghostty initialization failed", category: "surface")
            return
        }
        defer { ghostty_config_free(config) }
        do { try Self.loadConfiguration(config, theme: theme) }
        catch {
            theme = nil
            ghostty_config_finalize(config)
            VultoLog.error("Could not load the terminal theme", category: "surface")
        }
        appearance = Self.configuredAppearance(config, fallback: appearance, theme: theme)

        var callbacks = ghostty_runtime_config_s()
        callbacks.supports_selection_clipboard = false
        callbacks.wakeup_cb = { _ in
            DispatchQueue.main.async {
                if let app = GhosttyRuntime.shared.app { ghostty_app_tick(app) }
            }
        }
        callbacks.action_cb = { _, target, action in
            MainActor.assumeIsolated {
                GhosttyRuntime.handle(target, action)
            }
        }
        callbacks.close_surface_cb = { userdata, processAlive in
            MainActor.assumeIsolated {
                guard let view = GhosttyRuntime.view(userdata) else { return }
                DispatchQueue.main.async { [weak view] in
                    view?.requestWindowClose(confirm: processAlive)
                }
            }
        }
        callbacks.read_clipboard_cb = { userdata, location, state, mimes, count, list in
            MainActor.assumeIsolated {
                GhosttyRuntime.readClipboard(userdata, location, state, mimes, count, list)
            }
        }
        callbacks.confirm_read_clipboard_cb = { userdata, confirm, state, request in
            MainActor.assumeIsolated {
                guard let view = GhosttyRuntime.view(userdata), let surface = view.surface else { return }
                // The borrowed C buffers expire at the end of this callback.
                guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE,
                      let confirm, let contents = confirm.pointee.contents,
                      let entry = UnsafeBufferPointer(start: contents, count: confirm.pointee.contents_len).first(where: {
                          $0.mime.map { String(cString: $0) == "text/plain" } == true
                      }), let bytes = entry.data
                else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                let data = Data(bytes: bytes, count: entry.len)
                view.requestConfirmation("Paste potentially unsafe text?") { [weak view] approved in
                    guard let active = view?.surface, active == surface else { return }
                    if !approved {
                        ghostty_surface_deny_clipboard_request(active, state)
                        return
                    }
                    "text/plain".withCString { mime in
                        data.withUnsafeBytes { bytes in
                            var entry = ghostty_clipboard_content_s(mime: mime, data: bytes.bindMemory(to: CChar.self).baseAddress, len: bytes.count)
                            withUnsafePointer(to: &entry) {
                                var complete = ghostty_clipboard_complete_s(
                                    contents: $0, contents_len: 1, available: nil, available_len: 0,
                                    confirmed: true, remember: false
                                )
                                ghostty_surface_complete_clipboard_request(active, &complete, state)
                            }
                        }
                    }
                }
            }
        }
        callbacks.write_clipboard_cb = { userdata, location, contents, count, confirm in
            MainActor.assumeIsolated {
                guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents,
                      let entry = UnsafeBufferPointer(start: contents, count: count).first(where: {
                          $0.mime.map { String(cString: $0) == "text/plain" } ?? false
                      }), let bytes = entry.data,
                      let text = String(bytes: UnsafeRawBufferPointer(start: bytes, count: entry.len), encoding: .utf8)
                else { return }
                let write = {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                if confirm {
                    GhosttyRuntime.view(userdata)?.requestConfirmation("Allow this clipboard write?") { approved in
                        if approved { write() }
                    }
                } else {
                    write()
                }
            }
        }

        app = ghostty_app_new(&callbacks, config)
        if let app { ghostty_app_set_focus(app, NSApp.isActive) }
    }

    func shutdown() {
        guard let app else { return }
        for view in surfaces.allObjects { view.destroySurface() }
        self.app = nil
        ghostty_app_free(app)
    }

    func setActive(_ active: Bool) {
        if let app { ghostty_app_set_focus(app, active) }
    }

    private static func savedTheme() -> TerminalTheme? {
        let value = UserDefaults.standard.string(forKey: themeKey)
        return value.flatMap(TerminalTheme.init(rawValue:))
    }

    private static func loadConfiguration(_ config: ghostty_config_t, theme: TerminalTheme?) throws {
        // These defaults are owned by Vulto, then explicit Ghostty bindings load over them.
        let defaults = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".conf")
        defer { try? FileManager.default.removeItem(at: defaults) }
        let unbind = VultoShortcut.allCases.compactMap(\.ghosttyDefaultBinding)
            .map { "keybind = \($0)=unbind" }.joined(separator: "\n")
        try (unbind + "\nclipboard-paste-protection = false\n").write(to: defaults, atomically: true, encoding: .utf8)
        defaults.path.withCString { ghostty_config_load_file(config, $0) }
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        if FileManager.default.fileExists(atPath: appearanceFile.path) {
            appearanceFile.path.withCString { ghostty_config_load_file(config, $0) }
        }
        if let theme {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".conf")
            defer { try? FileManager.default.removeItem(at: url) }
            try theme.ghosttyConfiguration.write(to: url, atomically: true, encoding: .utf8)
            url.path.withCString { ghostty_config_load_file(config, $0) }
        }
        ghostty_config_finalize(config)
    }

    func selectTheme(_ theme: TerminalTheme?) throws {
        try reloadAppearance(theme: theme)
        UserDefaults.standard.set(theme?.rawValue ?? "ghostty", forKey: Self.themeKey)
    }

    private func reloadAppearance(theme: TerminalTheme?) throws {
        guard let app, let config = ghostty_config_new() else { throw AppearanceError.configUnavailable }
        defer { ghostty_config_free(config) }
        try Self.loadConfiguration(config, theme: theme)
        self.theme = theme
        appearance = Self.configuredAppearance(config, fallback: TerminalAppearance(), theme: theme)
        ghostty_app_update_config(app, config)
    }

    func saveAppearance(_ text: String) throws {
        let keys: Set<String> = [
            "theme", "font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic", "font-size",
            "foreground", "background", "background-opacity", "selection-foreground", "selection-background",
            "cursor-color", "cursor-text", "cursor-style", "cursor-style-blink", "palette",
            "window-padding-x", "window-padding-y", "cursor-click-to-move",
        ]
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.filter({ !$0.isEmpty && !$0.hasPrefix("#") }).allSatisfy({ line in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 && keys.contains(parts[0].trimmingCharacters(in: .whitespaces))
        }), !text.utf8.contains(0) else {
            throw AppearanceError.unsupportedOption
        }
        let directory = Self.appearanceFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let draft = directory.appendingPathComponent(UUID().uuidString + ".conf")
        defer { try? FileManager.default.removeItem(at: draft) }
        try text.write(to: draft, atomically: true, encoding: .utf8)
        guard let validation = ghostty_config_new() else { throw AppearanceError.configUnavailable }
        defer { ghostty_config_free(validation) }
        draft.path.withCString { ghostty_config_load_file(validation, $0) }
        ghostty_config_finalize(validation)
        if ghostty_config_diagnostics_count(validation) > 0 { throw AppearanceError.invalidValue }

        try text.write(to: Self.appearanceFile, atomically: true, encoding: .utf8)
        try reloadAppearance(theme: theme)
    }

    private enum AppearanceError: LocalizedError {
        case unsupportedOption, configUnavailable, invalidValue

        var errorDescription: String? {
            switch self {
            case .unsupportedOption: "Enter one supported Ghostty appearance setting per line."
            case .configUnavailable: "Ghostty could not load the appearance settings."
            case .invalidValue: "Ghostty rejected an appearance value. Check the option names and values."
            }
        }
    }

    private static func configuredAppearance(
        _ config: ghostty_config_t, fallback: TerminalAppearance, theme: TerminalTheme?
    ) -> TerminalAppearance {
        func color(_ key: String) -> Color? {
            var value = ghostty_config_color_s()
            guard key.withCString({ ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) })
            else { return nil }
            return Self.color(value.r, value.g, value.b)
        }

        var result = fallback
        result.theme = theme
        result.foreground = color("foreground") ?? result.foreground
        result.background = color("background") ?? result.background
        var fontSize: Float = 0
        if "font-size".withCString({ ghostty_config_get(config, &fontSize, $0, 9) }), fontSize > 0 {
            result.fontSize = CGFloat(fontSize)
        }
        return result
    }

    private static func color(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Color {
        Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }

    private static func view(_ userdata: UnsafeMutableRawPointer?) -> GhosttyTerminalSurface? {
        userdata.map { Unmanaged<GhosttyTerminalSurface>.fromOpaque($0).takeUnretainedValue() }
    }

    private static func handle(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
              let view = view(ghostty_surface_userdata(surface))
        else { return false }

        switch action.tag {
        case GHOSTTY_ACTION_CONFIG_CHANGE:
            if let config = action.action.config_change.config {
                view.publishAppearance(Self.configuredAppearance(config, fallback: view.terminalAppearance, theme: GhosttyRuntime.shared.theme))
            }
        case GHOSTTY_ACTION_COLOR_CHANGE:
            let change = action.action.color_change
            var appearance = view.terminalAppearance
            switch change.kind {
            case GHOSTTY_ACTION_COLOR_KIND_FOREGROUND: appearance.foreground = color(change.r, change.g, change.b)
            case GHOSTTY_ACTION_COLOR_KIND_BACKGROUND: appearance.background = color(change.r, change.g, change.b)
            default: return false
            }
            view.publishAppearance(appearance)
        case GHOSTTY_ACTION_PWD:
            if let path = action.action.pwd.pwd { view.workingDirectory = String(cString: path) }
        case GHOSTTY_ACTION_OPEN_URL:
            // Consume rejected terminal links so Ghostty cannot hand them to its fallback opener.
            let link = action.action.open_url
            guard let bytes = link.url,
                  let text = String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(link.len)), encoding: .utf8),
                  text.rangeOfCharacter(from: .controlCharacters) == nil,
                  let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty
            else { return true }
            _ = NSWorkspace.shared.open(url)
        case GHOSTTY_ACTION_NEW_TAB:
            DispatchQueue.main.async { [weak view] in view?.openTab?() }
        case GHOSTTY_ACTION_NEW_WINDOW:
            DispatchQueue.main.async { [weak view] in view?.openWindow?() }
        case GHOSTTY_ACTION_NEW_SPLIT:
            let direction: PaneDirection
            switch action.action.new_split {
            case GHOSTTY_SPLIT_DIRECTION_LEFT: direction = .left
            case GHOSTTY_SPLIT_DIRECTION_RIGHT: direction = .right
            case GHOSTTY_SPLIT_DIRECTION_UP: direction = .up
            case GHOSTTY_SPLIT_DIRECTION_DOWN: direction = .down
            default: return false
            }
            DispatchQueue.main.async { [weak view] in view?.onSplit?(direction) }
        case GHOSTTY_ACTION_CLOSE_WINDOW, GHOSTTY_ACTION_CLOSE_TAB:
            let confirm = ghostty_surface_needs_confirm_quit(surface)
            let entireWindow = action.tag == GHOSTTY_ACTION_CLOSE_WINDOW
            DispatchQueue.main.async { [weak view] in
                view?.requestWindowClose(confirm: confirm, entireTab: true, entireWindow: entireWindow)
            }
        case GHOSTTY_ACTION_PROGRESS_REPORT:
            view.reportTerminalProgress(action.action.progress_report.state)
        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            view.reportTerminalNotification(action.action.desktop_notification)
            return false
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            view.shellIntegrationEnded()
            return false
        case GHOSTTY_ACTION_RING_BELL:
            NSSound.beep()
        default:
            return false
        }
        return true
    }

    private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ state: UnsafeMutableRawPointer?,
        _ mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        _ count: Int,
        _ list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, !list, let surface = view(userdata)?.surface,
              let mimes, UnsafeBufferPointer(start: mimes, count: count).contains(where: {
                  $0.map { String(cString: $0) == "text/plain" } ?? false
              })
        else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        "text/plain".withCString { mime in
            text.withCString { bytes in
                var entry = ghostty_clipboard_content_s(mime: mime, data: bytes, len: text.utf8.count)
                withUnsafePointer(to: &entry) {
                    var complete = ghostty_clipboard_complete_s(
                        contents: $0, contents_len: 1, available: nil, available_len: 0,
                        confirmed: false, remember: false
                    )
                    ghostty_surface_complete_clipboard_request(surface, &complete, state)
                }
            }
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }
}
#endif

import Foundation
import RaioPalette

enum FilesystemSearch {
    static func isPath(_ query: String) -> Bool {
        query == "~" || query == "." || query == ".." || query.contains("/")
    }

    static func isSystemItem(_ item: PaletteItem) -> Bool { item.id.hasPrefix("system:") }

    @MainActor
    static func results(_ query: String, cwd: String, kind: PaletteKind?) async -> [PaletteItem] {
        if isPath(query) {
            return await Task.detached(priority: .userInitiated) {
                paths(query, cwd: cwd, kind: kind)
            }.value
        }

        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return [] }

        let search = NSMetadataQuery()
        search.notificationBatchingInterval = 0.05
        search.searchScopes = [NSMetadataQueryIndexedLocalComputerScope]
        search.predicate = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, query)
        guard search.start() else { return [] }
        defer { search.stop() }
        for _ in 0 ..< 12 {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return [] }
            if (!search.isGathering && search.resultCount > 0) || search.resultCount >= 80 { break }
        }

        search.disableUpdates()
        let urls = (0 ..< min(search.resultCount, 120)).compactMap { index -> URL? in
            guard let result = search.result(at: index) as? NSMetadataItem else { return nil }
            if let url = result.value(forAttribute: NSMetadataItemURLKey) as? URL { return url }
            return (result.value(forAttribute: NSMetadataItemPathKey) as? String).map(URL.init(fileURLWithPath:))
        }
        search.enableUpdates()
        return await Task.detached(priority: .userInitiated) {
            let candidates = urls.compactMap { item($0, kind: kind) }
            return PaletteSearch(limit: 25).search(query: query, items: candidates)
        }.value
    }

    private static func paths(_ query: String, cwd: String, kind: PaletteKind?) -> [PaletteItem] {
        let expanded = (query as NSString).expandingTildeInPath
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        let url = URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL
        let exact = item(url, kind: kind)
        let browsing = query.hasSuffix("/") || [".", "..", "~"].contains(query)
        let directory = browsing ? url : url.deletingLastPathComponent()
        let prefix = browsing ? "" : url.lastPathComponent
        let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let matching = children.filter {
            $0.path != exact?.payload && (prefix.isEmpty || $0.lastPathComponent.localizedStandardContains(prefix))
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return (exact.map { [$0] } ?? []) + matching.lazy.compactMap { item($0, kind: kind) }.prefix(50)
    }

    private static func item(_ url: URL, kind: PaletteKind?) -> PaletteItem? {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
        let actual: PaletteKind = directory.boolValue ? .directory : .file
        guard kind == nil || kind == actual else { return nil }
        return PaletteItem(
            id: "system:" + url.path, title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
            subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
            kind: actual, payload: url.path
        )
    }
}

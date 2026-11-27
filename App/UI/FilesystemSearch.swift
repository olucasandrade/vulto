import Foundation
import VultoPalette

enum FilesystemSearch {
    static func isPath(_ query: String) -> Bool {
        query == "~" || query == "." || query == ".." || query.contains("/")
    }

    @MainActor
    static func folders(_ query: String, cwd: String) async -> [PaletteItem] {
        if isPath(query) {
            return await Task.detached(priority: .userInitiated) {
                paths(query, cwd: cwd)
            }.value
        }

        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return [] }

        let search = NSMetadataQuery()
        search.notificationBatchingInterval = 0.05
        search.searchScopes = [NSMetadataQueryIndexedLocalComputerScope]
        search.predicate = NSPredicate(format: "%K CONTAINS[cd] %@ AND %K == %@", NSMetadataItemFSNameKey, query, NSMetadataItemContentTypeTreeKey, "public.folder")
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
            let candidates = urls.compactMap { item($0) }
            return PaletteSearch(limit: 25).search(query: query, items: candidates)
        }.value
    }

    static func children(of directory: URL, matching query: String) -> [PaletteItem] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let sorted = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if query.isEmpty { return Array(sorted.lazy.compactMap(item).prefix(50)) }
        return PaletteSearch(limit: 40).search(query: query, items: sorted.compactMap(item))
    }

    static func descendants(of directory: URL, matching query: String) -> [PaletteItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        guard let entries = FileManager.default.enumerator(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }
        ) else { return [] }

        var folders: [PaletteItem] = []
        for case let url as URL in entries {
            guard !Task.isCancelled else { return [] }
            guard entries.level > 1,
                  let properties = try? url.resourceValues(forKeys: keys),
                  properties.isDirectory == true, properties.isPackage != true
            else { continue }
            folders.append(folderItem(url))
        }
        return PaletteSearch(limit: 40).search(query: query, items: folders)
    }

    private static func paths(_ query: String, cwd: String) -> [PaletteItem] {
        let expanded = (query as NSString).expandingTildeInPath
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        let url = URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL
        let exact = item(url)
        let browsing = query.hasSuffix("/") || [".", "..", "~"].contains(query)
        let directory = browsing ? url : url.deletingLastPathComponent()
        let prefix = browsing ? "" : url.lastPathComponent
        let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey])) ?? []
        let matching = children.filter {
            $0.path != exact?.payload && (prefix.isEmpty || $0.lastPathComponent.localizedStandardContains(prefix))
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return (exact.map { [$0] } ?? []) + matching.lazy.compactMap { item($0) }.prefix(50)
    }

    private static func item(_ url: URL) -> PaletteItem? {
        guard let properties = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              properties.isDirectory == true, properties.isPackage != true
        else { return nil }
        return folderItem(url)
    }

    private static func folderItem(_ url: URL) -> PaletteItem {
        PaletteItem(
            id: "system:" + url.path, title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
            subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
            kind: .directory, payload: url.path
        )
    }
}

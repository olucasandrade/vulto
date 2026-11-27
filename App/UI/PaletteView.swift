import AppKit
import RaioPalette
import RaioSecrets
import SwiftUI

struct PaletteView: View {
    @Environment(WindowSession.self) private var session
    @Environment(\.openSettings) private var openSettings

    private var foreground: Color { session.terminalAppearance.foreground }
    private var muted: Color { foreground.opacity(0.68) }
    @FocusState private var searchFocused: Bool
    @State private var snapshot: PaletteSnapshot?
    @State private var appliedSearch: SearchInput?
    @State private var sourceID = UUID()
    @State private var results: [PaletteItem] = []
    @State private var selectedID: String?
    @State private var error: String?
    @State private var findingPaths = false
    @State private var activation: Task<Void, Never>?

    private struct SearchInput: Equatable {
        let query: String
        let sourceID: UUID
        let filesOnly: Bool
    }

    private var searchInput: SearchInput {
        SearchInput(query: session.paletteQuery, sourceID: sourceID, filesOnly: session.paletteFilesOnly)
    }

    private static let actions = [
        PaletteItem(id: "action:panel", title: "Toggle Agent", subtitle: "⌘L", kind: .action, payload: "panel"),
        PaletteItem(id: "action:tab", title: "New Tab", subtitle: "⌘T", kind: .action, payload: "tab"),
        PaletteItem(id: "action:window", title: "New Window", subtitle: "⌘N", kind: .action, payload: "window"),
        PaletteItem(id: "action:right", title: "Split Right", subtitle: "⌘D", kind: .action, payload: "right"),
        PaletteItem(id: "action:down", title: "Split Down", subtitle: "⇧⌘D", kind: .action, payload: "down"),
        PaletteItem(id: "action:home", title: "Browse Home Folder", subtitle: "~", kind: .action, payload: "home"),
        PaletteItem(id: "action:root", title: "Browse Macintosh", subtitle: "/", kind: .action, payload: "root"),
        PaletteItem(id: "action:finder", title: "Open Current Folder in Finder", subtitle: "Finder", kind: .action, payload: "finder"),
        PaletteItem(id: "action:commit", title: "Draft Commit Message", subtitle: "Staged changes", kind: .action, payload: "commit"),
        PaletteItem(id: "action:ask", title: "Ask AI", subtitle: "⌘A", kind: .action, payload: "ask"),
        PaletteItem(id: "action:settings", title: "Settings", subtitle: "⌘S", kind: .action, payload: "settings"),
    ]

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField(session.paletteFilesOnly ? "Find a file or folder" : "Search actions, files, and folders", text: $session.paletteQuery)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onKeyPress(keys: [.upArrow, .downArrow, .rightArrow, .return, .escape], phases: [.down, .repeat]) { press in
                        handleKey(press)
                    }
                    .onSubmit { activateSelected() }
                Text("Esc").foregroundStyle(muted)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .background(foreground.opacity(0.07))
            if !session.paletteFilesOnly {
                HStack(spacing: 18) {
                    filterButton("Files", prefix: "files:")
                    filterButton("Directories", prefix: "dirs:")
                    filterButton("Actions", prefix: "actions:")
                }
                .padding(.horizontal, 8)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(muted)
                    .textSelection(.enabled)
            }
            if !results.isEmpty {
                resultList
            } else if snapshot == nil || findingPaths {
                TerminalProgress(label: "Finding files…").padding(6)
            } else {
                Text("No matches").foregroundStyle(muted).padding(6)
            }
            if let selected = results.first(where: { $0.id == selectedID }) {
                Text(FilesystemSearch.isSystemItem(selected) ? (selected.kind == .directory ? "↵ Open  ·  ⌥→ Browse  ·  ⌥↵ Insert path" : "↵ Open  ·  ⌥↵ Insert path") : selected.kind == .file
                    ? (session.paletteFilesOnly ? "↵ Open file  ·  ⌥↵ Insert path" : "↵ Insert path  ·  ⌘↵ Open file")
                    : "↑ ↓ Select  ·  ↵ Activate")
                    .font(.caption.monospaced())
                    .foregroundStyle(muted)
            }
            if snapshot?.filesWereCapped == true {
                Text("Showing the first \(PaletteIndex.fileLimit.formatted()) files.")
                    .font(.caption)
                    .foregroundStyle(muted)
            }
        }
        .padding(14)
        .frame(maxWidth: 575)
        .padding(.horizontal, 14)
        .background(session.terminalAppearance.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(foreground.opacity(0.23)) }
        .shadow(radius: 18, y: 7)
        .padding(.top, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Color.black.opacity(0.14).onTapGesture { session.closePalette() } }
        .task { await loadIndex() }
        .task(id: searchInput) {
            await refreshResults()
        }
        .onDisappear { activation?.cancel() }
    }

    private func filterButton(_ title: String, prefix: String) -> some View {
        Button(title) {
            session.paletteQuery = prefix + " " + parsedQuery().query
            searchFocused = true
        }
        .buttonStyle(.plain)
        .foregroundStyle(session.paletteQuery.hasPrefix(prefix) ? foreground : muted)
    }

    private func parsedQuery() -> (query: String, kind: PaletteKind?) {
        let text = session.paletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if session.paletteFilesOnly { return (text, nil) }
        let filters: [(String, PaletteKind)] = [("files:", .file), ("dirs:", .directory), ("actions:", .action)]
        for (prefix, kind) in filters where text.lowercased().hasPrefix(prefix) {
            return (String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces), kind)
        }
        return (text, nil)
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { item in
                        Button {
                            selectedID = item.id
                            activate(item)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: icon(item.kind))
                                    .foregroundStyle(muted)
                                    .frame(width: 18)
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(item.subtitle).font(.caption).foregroundStyle(muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .background {
                                if item.id == selectedID {
                                    RoundedRectangle(cornerRadius: 5).fill(foreground.opacity(0.13))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
            }
            .frame(maxHeight: 290)
            .onChange(of: selectedID) { _, id in
                if let id { scroll.scrollTo(id) }
            }
        }
    }

    private func loadIndex() async {
        searchFocused = true
        let directory = session.workingDirectory
        let index = WindowSession.paletteIndex
        let actions = Self.actions + (session.failedCommand == nil ? [] : [
            PaletteItem(id: "action:failed", title: "Ask Why It Failed", subtitle: "⇧⌘A", kind: .action, payload: "failed"),
        ])
        let worker = Task.detached(priority: .userInitiated) { index.load(cwd: directory, actions: actions) }
        let loaded = await worker.value
        guard !Task.isCancelled else { return }
        snapshot = loaded
        sourceID = UUID()
    }

    private func refreshResults() async {
        let items = snapshot?.items ?? Self.actions
        let input = searchInput
        let (query, kind) = parsedQuery()
        let worker = Task.detached(priority: .userInitiated) {
            let scoped = items.filter { item in
                if input.filesOnly { return item.kind == .file || item.kind == .directory }
                return kind == nil || item.kind == kind
            }
            let ordered = query.isEmpty
                ? scoped.filter { $0.kind == .action } + scoped.filter { $0.kind != .action }
                : scoped
            return PaletteSearch(limit: query.isEmpty ? 120 : 32).search(query: query, items: ordered)
        }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, input == searchInput else { return }
        let isPath = FilesystemSearch.isPath(query)
        publish(isPath ? [] : matches, for: input)
        findingPaths = kind != .action && !query.isEmpty
        guard findingPaths else { return }
        let systemItems = await FilesystemSearch.results(query, cwd: session.workingDirectory, kind: kind)
        guard !Task.isCancelled, input == searchInput else { return }
        findingPaths = false
        let systemPaths = Set(systemItems.map(\.payload))
        let local = matches.filter { item in
            guard item.kind == .file, let root = snapshot?.repositoryRoot else { return !systemPaths.contains(item.payload) }
            return !systemPaths.contains(URL(fileURLWithPath: root).appendingPathComponent(item.payload).path)
        }
        publish(isPath ? systemItems : systemItems + local, for: input)
    }

    private func publish(_ matches: [PaletteItem], for input: SearchInput) {
        results = matches
        appliedSearch = input
        if !matches.contains(where: { $0.id == selectedID }) { selectedID = matches.first?.id }
        error = nil
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape:
            session.closePalette()
        case .upArrow:
            moveSelection(-1)
        case .downArrow:
            moveSelection(1)
        case .rightArrow:
            guard press.modifiers.contains(.option),
                  let selected = results.first(where: { $0.id == selectedID }), selected.kind == .directory
            else { return .ignored }
            session.paletteQuery = selected.payload.hasSuffix("/") ? selected.payload : selected.payload + "/"
        case .return:
            activateSelected(external: press.modifiers.contains(.command) || press.modifiers.contains(.option))
        default:
            return .ignored
        }
        return .handled
    }

    private func moveSelection(_ offset: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + offset, 0), results.count - 1)
        selectedID = results[next].id
    }

    private func activateSelected(external: Bool = false) {
        guard let item = results.first(where: { $0.id == selectedID }) else { return }
        activate(item, external: external)
    }

    private func activate(_ item: PaletteItem, external: Bool = false) {
        guard activation == nil, appliedSearch == searchInput else { return }
        error = nil
        if FilesystemSearch.isSystemItem(item) {
            if external { insert(PaletteIndex.quote(item.payload)) }
            else { open(URL(fileURLWithPath: item.payload)) }
            return
        }
        switch item.kind {
        case .file:
            guard let root = snapshot?.repositoryRoot else { return }
            if external != session.paletteFilesOnly {
                let file = URL(fileURLWithPath: root).appendingPathComponent(item.payload)
                if NSWorkspace.shared.open(file) { session.closePalette() }
                else { error = "Could not open the selected file." }
            } else {
                let path = PaletteIndex.relativePath(item.payload, root: root, cwd: session.workingDirectory)
                insert(PaletteIndex.quote(path))
            }
        case .directory:
            if session.paletteFilesOnly && !external {
                open(URL(fileURLWithPath: item.payload))
                return
            }
            insert("cd " + PaletteIndex.quote(item.payload) + "\n", requiresEmptyInput: true)
        case .branch:
            checkAndCheckout(item.payload)
        case .command:
            insert(item.payload.trimmingCharacters(in: .newlines))
        case .action:
            switch item.payload {
            case "panel":
                session.closePalette(restoreFocus: false)
                session.togglePanel()
            case "tab":
                session.closePalette(restoreFocus: false)
                session.newTab?()
            case "window", "right", "down":
                session.closePalette(restoreFocus: false)
                if item.payload == "window" { session.newWindow?() }
                else { session.split?(item.payload == "down" ? .down : .right) }
            case "failed":
                session.closePalette(restoreFocus: false)
                session.askAboutFailure()
            case "home": session.paletteQuery = "~/"
            case "root": session.paletteQuery = "/"
            case "finder": open(URL(fileURLWithPath: session.workingDirectory))
            case "ask":
                session.closePalette(restoreFocus: false)
                session.openAgent()
            case "settings":
                session.closePalette()
                openSettings()
            case "commit":
                session.closePalette(restoreFocus: false)
                session.commitRequest = CommitDraftRequest(cwd: session.workingDirectory)
            default:
                break
            }
        }
    }

    private func open(_ url: URL) {
        if NSWorkspace.shared.open(url) { session.closePalette() }
        else { error = "Could not open the selected path." }
    }

    private func insert(_ text: String, requiresEmptyInput: Bool = false) {
        guard let terminal = session.terminal, terminal.isAtPrompt else {
            error = "Wait for an interactive zsh prompt."
            return
        }
        guard !requiresEmptyInput || terminal.isInputEmpty else {
            error = "Clear the current command before running this action."
            return
        }
        if terminal.sendText(text) { session.closePalette() }
        else { error = "Could not send text to the terminal." }
    }

    private func checkAndCheckout(_ branch: String) {
        let cwd = session.workingDirectory
        let index = WindowSession.paletteIndex
        activation = Task {
            defer { activation = nil }
            let check = await Task.detached(priority: .userInitiated) {
                Result { try index.cleanForCheckout(cwd: cwd) }
            }.value
            guard !Task.isCancelled else { return }
            switch check {
            case .success:
                guard session.workingDirectory == cwd else {
                    error = "The terminal directory changed. Reopen Quick Open."
                    return
                }
                let command = #"if ( raio_quick_open_status=$(git status --porcelain) && [ -z "$raio_quick_open_status" ] ); then git checkout "#
                    + PaletteIndex.quote(branch)
                    + "; else printf '%s\\n' 'Commit or stash your changes before switching branches.'; fi"
                insert(command + "\n", requiresEmptyInput: true)
            case .failure(let failure):
                error = SecretRedactor().redact(failure.localizedDescription)
            }
        }
    }

    private func icon(_ kind: PaletteKind) -> String {
        switch kind {
        case .file: "doc"
        case .directory: "folder"
        case .branch: "point.topleft.down.to.point.bottomright.curvepath"
        case .command: "terminal"
        case .action: "command"
        }
    }
}

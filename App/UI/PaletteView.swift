import AppKit
import VultoPalette
import VultoSecrets
import SwiftUI

struct PaletteView: View {
    @Environment(WindowSession.self) private var session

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
    @State private var browsingFolder: String?
    @State private var activation: Task<Void, Never>?

    private struct SearchInput: Equatable {
        let query: String
        let sourceID: UUID
        let foldersOnly: Bool
        let browsingFolder: String?
    }

    private var searchInput: SearchInput {
        SearchInput(query: session.paletteQuery, sourceID: sourceID, foldersOnly: session.paletteFoldersOnly, browsingFolder: browsingFolder)
    }

    private static let actions = [
        PaletteItem(id: "action:quick-terminal", title: "Toggle Quick Terminal", subtitle: "⌃`", kind: .action, payload: "quick-terminal"),
        PaletteItem(id: "action:panel", title: "Toggle Agent", subtitle: "⌘L", kind: .action, payload: "panel"),
        PaletteItem(id: "action:tab", title: "New Tab", subtitle: "⌘T", kind: .action, payload: "tab"),
        PaletteItem(id: "action:window", title: "New Window", subtitle: "⌘N", kind: .action, payload: "window"),
        PaletteItem(id: "action:right", title: "Split Right", subtitle: "⌘D", kind: .action, payload: "right"),
        PaletteItem(id: "action:down", title: "Split Down", subtitle: "⇧⌘D", kind: .action, payload: "down"),
        PaletteItem(id: "action:home", title: "Browse Home Folder", subtitle: "~", kind: .action, payload: "home"),
        PaletteItem(id: "action:root", title: "Browse Macintosh", subtitle: "/", kind: .action, payload: "root"),
        PaletteItem(id: "action:commit", title: "Draft Commit Message", subtitle: "Staged changes", kind: .action, payload: "commit"),
        PaletteItem(id: "action:ask", title: "Ask AI", subtitle: "⌘A", kind: .action, payload: "ask"),
        PaletteItem(id: "action:settings", title: "Settings", subtitle: "⌘S", kind: .action, payload: "settings"),
    ]

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField(session.paletteFoldersOnly ? "Find a folder" : "Search actions and folders", text: $session.paletteQuery)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { activateSelected() }
                Text("Esc").foregroundStyle(muted)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .background(foreground.opacity(0.07))
            if let folder = browsingFolder {
                HStack {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Button("Open in Terminal") { changeDirectory(to: folder) }
                        .buttonStyle(TerminalActionStyle())
                }
                .font(.caption.monospaced())
                .foregroundStyle(muted)
                .padding(.horizontal, 8)
            }
            if !session.paletteFoldersOnly && browsingFolder == nil {
                HStack(spacing: 18) {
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
                TerminalProgress(label: "Finding folders…").padding(6)
            } else {
                Text(browsingFolder != nil && session.paletteQuery.isEmpty ? "No subfolders" : "No matches")
                    .foregroundStyle(muted).padding(6)
            }
            if let selected = results.first(where: { $0.id == selectedID }) {
                Text(selected.kind == .directory
                    ? "↵ Open in Terminal  ·  ← Parent  ·  → Browse"
                    : "↑ ↓ Select  ·  ↵ Activate")
                    .font(.caption.monospaced())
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
        .onAppear { session.paletteKeyDown = handleKey }
        .onChange(of: session.paletteFoldersOnly) { _, _ in
            browsingFolder = nil
            selectedID = nil
            searchFocused = true
        }
        .onDisappear {
            session.paletteKeyDown = nil
            activation?.cancel()
        }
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
        if session.paletteFoldersOnly || browsingFolder != nil { return (text, .directory) }
        let filters: [(String, PaletteKind)] = [("dirs:", .directory), ("actions:", .action)]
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
        let worker = Task.detached(priority: .userInitiated) { index.load(cwd: directory, actions: actions, includeFiles: false) }
        let loaded = await worker.value
        guard !Task.isCancelled else { return }
        snapshot = loaded
        sourceID = UUID()
    }

    private func refreshResults() async {
        let items = snapshot?.items ?? Self.actions
        let input = searchInput
        let (query, kind) = parsedQuery()
        let cwd = session.workingDirectory
        let base = browsingFolder ?? cwd
        let isPath = FilesystemSearch.isPath(query)
        let worker = Task.detached(priority: .userInitiated) {
            let scoped = items.filter { item in
                input.browsingFolder == nil && item.kind != .file && (kind == nil || item.kind == kind)
            }
            let indexed = PaletteSearch(limit: query.isEmpty ? 120 : 32).search(query: query, items: scoped)
            guard kind != .action, !isPath else { return indexed }
            let directory = URL(fileURLWithPath: base, isDirectory: true)
            let local = FilesystemSearch.children(of: directory, matching: query)
            let paths = Set(local.map(\.payload))
            let actions = query.isEmpty ? indexed.filter { $0.kind == .action } : []
            let rest = indexed.filter { !(query.isEmpty && $0.kind == .action) && ($0.kind != .directory || !paths.contains($0.payload)) }
            return actions + local + rest
        }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, input == searchInput else { return }
        publish(isPath ? [] : matches, for: input)
        findingPaths = kind != .action && !query.isEmpty
        guard findingPaths else { return }
        await withTaskGroup(of: (local: Bool, items: [PaletteItem]).self) { group in
            if !isPath {
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return (true, []) }
                    return (true, FilesystemSearch.descendants(of: URL(fileURLWithPath: base, isDirectory: true), matching: query))
                }
            }
            if input.browsingFolder == nil || isPath {
                group.addTask { await (false, FilesystemSearch.folders(query, cwd: base)) }
            }
            var local: [PaletteItem] = []
            var system: [PaletteItem] = []
            for await batch in group {
                guard !Task.isCancelled, input == searchInput else { break }
                if batch.local { local = batch.items }
                else { system = batch.items }
                var seen = Set<String>()
                let merged = (matches + local + system).filter {
                    $0.kind != .directory || seen.insert($0.payload).inserted
                }
                publish(isPath ? system : merged, for: input)
            }
            if !Task.isCancelled, input == searchInput { findingPaths = false }
        }
    }

    private func publish(_ matches: [PaletteItem], for input: SearchInput) {
        results = matches
        appliedSearch = input
        if !matches.contains(where: { $0.id == selectedID }) { selectedID = matches.first?.id }
        error = nil
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch event.keyCode {
        case 125 where modifiers.isEmpty: moveSelection(1)
        case 126 where modifiers.isEmpty: moveSelection(-1)
        case 124 where modifiers.isEmpty || modifiers == .option:
            guard appliedSearch == searchInput,
                  let selected = results.first(where: { $0.id == selectedID }), selected.kind == .directory
            else { return false }
            if !event.isARepeat { browse(selected.payload) }
        case 123 where modifiers.isEmpty:
            guard appliedSearch == searchInput else { return false }
            let selected = results.first { $0.id == selectedID && $0.kind == .directory }
            guard let path = browsingFolder ?? selected?.payload else { return false }
            if !event.isARepeat { browse(URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent().path) }
        case 36, 76:
            guard modifiers.isEmpty || modifiers == .command || modifiers == .option else { return false }
            if !event.isARepeat { activateSelected(external: !modifiers.isEmpty) }
        default:
            return false
        }
        return true
    }

    private func moveSelection(_ offset: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + offset, 0), results.count - 1)
        selectedID = results[next].id
    }

    private func browse(_ path: String) {
        browsingFolder = path.isEmpty ? "/" : path
        session.paletteQuery = ""
        selectedID = nil
        searchFocused = true
    }

    private func activateSelected(external: Bool = false) {
        if let item = results.first(where: { $0.id == selectedID }) {
            activate(item, external: external)
        } else if let folder = browsingFolder, appliedSearch == searchInput, session.paletteQuery.isEmpty, !external {
            changeDirectory(to: folder)
        }
    }

    private func activate(_ item: PaletteItem, external: Bool = false) {
        guard activation == nil, appliedSearch == searchInput else { return }
        error = nil
        switch item.kind {
        case .file:
            break
        case .directory:
            if external { insert(PaletteIndex.quote(item.payload)) }
            else { changeDirectory(to: item.payload) }
        case .branch:
            checkAndCheckout(item.payload)
        case .command:
            insert(item.payload.trimmingCharacters(in: .newlines))
        case .action:
            switch item.payload {
            case "quick-terminal":
                session.closePalette(restoreFocus: false)
                QuickTerminalController.shared.toggle()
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
            case "home": browse(FileManager.default.homeDirectoryForCurrentUser.path)
            case "root": browse("/")
            case "ask":
                session.closePalette(restoreFocus: false)
                session.openAgent()
            case "settings":
                session.closePalette()
                session.openSettings?()
            case "commit":
                session.closePalette(restoreFocus: false)
                session.commitRequest = CommitDraftRequest(cwd: session.workingDirectory)
            default:
                break
            }
        }
    }

    private func changeDirectory(to path: String) {
        guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            error = "This folder name contains characters that cannot be entered at the prompt."
            return
        }
        insert("cd -- " + PaletteIndex.quote(path) + "\n", requiresEmptyInput: true)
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
                let command = #"if ( vulto_quick_open_status=$(git status --porcelain) && [ -z "$vulto_quick_open_status" ] ); then git checkout "#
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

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
        PaletteItem(id: "action:tab", title: "New Tab", subtitle: "Terminal", kind: .action, payload: "tab"),
        PaletteItem(id: "action:commit", title: "Draft Commit Message", subtitle: "Staged changes", kind: .action, payload: "commit"),
        PaletteItem(id: "action:ask", title: "Ask Agent", subtitle: "⌘K", kind: .action, payload: "ask"),
        PaletteItem(id: "action:settings", title: "Settings", subtitle: "⌘,", kind: .action, payload: "settings"),
    ]

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField(session.paletteFilesOnly ? "Find a file" : "Find files, directories, and actions", text: $session.paletteQuery)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: [.down, .repeat]) { press in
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
            if snapshot == nil {
                ProgressView("Indexing files…").controlSize(.small).padding(6)
            } else if results.isEmpty {
                Text("No matches").foregroundStyle(muted).padding(6)
            } else {
                resultList
            }
            if let selected = results.first(where: { $0.id == selectedID }) {
                Text(selected.kind == .file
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
        .frame(width: 575)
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
        if session.paletteFilesOnly { return (text, .file) }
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
        let actions = Self.actions
        let worker = Task.detached(priority: .userInitiated) { index.load(cwd: directory, actions: actions) }
        let loaded = await worker.value
        guard !Task.isCancelled else { return }
        snapshot = loaded
        sourceID = UUID()
    }

    private func refreshResults() async {
        guard let snapshot else { return }
        let input = searchInput
        let (query, kind) = parsedQuery()
        let worker = Task.detached(priority: .userInitiated) {
            let items = kind.map { filter in snapshot.items.filter { $0.kind == filter } } ?? snapshot.items
            return PaletteSearch(limit: query.isEmpty ? 120 : 50).search(query: query, items: items)
        }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, input == searchInput else { return }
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

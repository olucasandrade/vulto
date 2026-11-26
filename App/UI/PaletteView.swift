import AppKit
import RaioPalette
import RaioSecrets
import SwiftUI

struct PaletteView: View {
    @Environment(WindowSession.self) private var session
    @FocusState private var searchFocused: Bool
    @State private var snapshot: PaletteSnapshot?
    @State private var sourceID = UUID()
    @State private var results: [PaletteItem] = []
    @State private var selectedID: String?
    @State private var error: String?
    @State private var activation: Task<Void, Never>?

    private struct SearchInput: Equatable {
        let query: String
        let sourceID: UUID
    }

    private static let actions = [
        PaletteItem(id: "action:panel", title: "Toggle Agent Panel", subtitle: "⌘L", kind: .action, payload: "panel"),
        PaletteItem(id: "action:tab", title: "New Tab", subtitle: "Terminal", kind: .action, payload: "tab"),
        PaletteItem(id: "action:commit", title: "Draft Commit Message", subtitle: "Staged changes", kind: .action, payload: "commit"),
        PaletteItem(id: "action:ask", title: "Inline Ask", subtitle: "⌘K", kind: .action, payload: "ask"),
    ]

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 10) {
            TextField("Quick Open", text: $session.paletteQuery)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($searchFocused)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: [.down, .repeat]) { press in
                    handleKey(press)
                }
                .onSubmit { activateSelected() }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if snapshot == nil {
                ProgressView("Indexing files…").controlSize(.small).padding(6)
            } else if results.isEmpty {
                Text("No matches").foregroundStyle(.secondary).padding(6)
            } else {
                resultList
            }
            if snapshot?.filesWereCapped == true {
                Text("Showing the first \(PaletteIndex.fileLimit.formatted()) files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 530)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .shadow(radius: 18, y: 7)
        .padding(.top, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Color.black.opacity(0.14).onTapGesture { session.closePalette() } }
        .task { await loadIndex() }
        .task(id: SearchInput(query: session.paletteQuery, sourceID: sourceID)) {
            await refreshResults()
        }
        .onDisappear { activation?.cancel() }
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
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .background {
                                if item.id == selectedID {
                                    RoundedRectangle(cornerRadius: 5).fill(.quaternary)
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
        let query = session.paletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let worker = Task.detached(priority: .userInitiated) {
            PaletteSearch(limit: query.isEmpty ? 120 : 50).search(query: query, items: snapshot.items)
        }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        results = matches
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
        guard activation == nil else { return }
        error = nil
        switch item.kind {
        case .file:
            guard let root = snapshot?.repositoryRoot else { return }
            if external {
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
                session.inlineAskVisible = true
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

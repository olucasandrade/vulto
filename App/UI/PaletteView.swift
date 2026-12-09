import AppKit
import VultoAgent
import VultoComplete
import VultoCore
import VultoPalette
import VultoSecrets
import SwiftUI

struct PaletteView: View {
    @Environment(WindowSession.self) private var session
    @State private var shortcuts = ShortcutSettings.shared
    @State private var clipboard = ClipboardHistory.shared
    @State private var updates = ReleaseUpdates.shared

    private var appearance: TerminalAppearance { session.terminalAppearance }
    private var foreground: Color { appearance.foreground }
    private var muted: Color { appearance.muted }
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
    @State private var activationID: UUID?
    @State private var activeItemID: String?
    @State private var loadingAction: String?
    @State private var workflow: WorkflowList?
    @State private var conversations: [ConversationRow] = []
    @State private var conversationSearchIncomplete = false

    private struct ConversationRow: Sendable {
        let item: PaletteItem
        let liveID: UUID?
        let request: AgentSession.ConversationRequest?
        let preview: String
        let isSaved: Bool
        let updatedAt: Date?

        static func search(_ rows: [ConversationRow], query: String) -> [PaletteItem] {
            let recent = rows.sorted {
                let left = $0.updatedAt ?? .distantPast
                let right = $1.updatedAt ?? .distantPast
                if left != right { return left > right }
                return $0.item.id < $1.item.id
            }
            guard !query.isEmpty else { return recent.map(\.item) }
            let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
            let ranked: [(item: PaletteItem, score: Int)] = recent.compactMap { row in
                let fields = [row.preview, row.item.subtitle]
                var score = 0
                for term in terms {
                    if row.item.title.localizedCaseInsensitiveContains(term) { score += 3 }
                    else if fields.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { score += 2 }
                    else if FuzzyMatcher.score(query: term, candidate: row.item.title) != nil { score += 1 }
                    else { return nil }
                }
                return (row.item, score)
            }
            return ranked.sorted { $0.score > $1.score }.map(\.item)
        }
    }

    private struct WorkflowList {
        let title: String
        let searchHint: String
        let emptyMessage: String
        let rootQuery: String
        let items: [PaletteItem]
        var history: HistoryResults?
        var isConversationSearch = false
        var isClipboardHistory = false
        let select: (PaletteItem) -> Void
    }

    private struct WorkflowTarget {
        let origin: WindowSession.PaletteOrigin
        let cwd: String
        let directoryRevision: Int
        let prompt: PromptRevision?
    }

    private struct HistoryResults: Sendable {
        let entries: [PaletteHistory.Entry]
        let cwd: String
        let worktree: String?
    }

    private struct SearchInput: Equatable {
        let query: String
        let sourceID: UUID
        let foldersOnly: Bool
        let browsingFolder: String?
    }

    private var searchInput: SearchInput {
        SearchInput(query: session.paletteQuery, sourceID: sourceID, foldersOnly: session.paletteFoldersOnly, browsingFolder: browsingFolder)
    }

    private static let actions: [(VultoShortcut, String)] = [
        (.switchSession, "switch-session"), (.renameSession, "rename-session"), (.sidebar, "sidebar"),
        (.worktree, "worktree"), (.saveLayout, "save-layout"), (.openLayout, "open-layout"),
        (.previousSession, "previous-session"), (.nextSession, "next-session"),
        (.quickTerminal, "quick-terminal"), (.shrinkQuickTerminal, "shrink-quick-terminal"),
        (.expandQuickTerminal, "expand-quick-terminal"), (.agent, "panel"), (.tab, "tab"), (.window, "window"),
        (.splitRight, "right"), (.splitDown, "down"), (.home, "home"), (.root, "root"),
        (.commit, "commit"), (.ask, "ask"), (.settings, "settings"), (.finder, "finder"),
        (.copyBranch, "copy-branch"), (.hold, "hold"), (.server, "server"), (.scripts, "scripts"),
        (.clipboardHistory, "clipboard"), (.checkUpdates, "updates"), (.history, "history"), (.searchConversations, "conversations"), (.failedCommand, "failed"),
    ]

    @AppStorage("showSessionSidebar") private var showSidebar = false

    private var rootActions: [PaletteItem] {
        Self.actions.compactMap { action, payload in
            guard action.available(in: session) else { return nil }
            if action == .failedCommand, session.failedCommand == nil { return nil }
            let restoring = action == .hold && session.paletteOrigin?.terminal?.hasHeldCommand == true
            let title = switch action {
            case .checkUpdates: updates.available.map { "Download Vulto \($0.version)" } ?? action.title
            case .sidebar: showSidebar ? "Hide Session Sidebar" : "Show Session Sidebar"
            case .hold: restoring ? "Restore Held Command" : "Hold My Command"
            case .tab where showSidebar && session.isWorkspaceSession: "New Session"
            default: action.title
            }
            return PaletteItem(id: "action:\(payload)", title: title, subtitle: shortcuts.label(action),
                               kind: .action, payload: restoring ? "restore" : payload)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(appearance.accent)
                TextField(workflow?.searchHint ?? (session.paletteFoldersOnly ? "Find a folder" : "Search actions and folders"),
                          text: Binding(get: { session.paletteQuery }, set: {
                              error = nil
                              session.paletteQuery = $0
                          }))
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                TerminalShortcutHint(keys: shortcuts.label(.paletteDismiss)).foregroundStyle(muted)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .background(appearance.control, in: RoundedRectangle(cornerRadius: 5))
            if let workflow {
                Text(workflow.title).foregroundStyle(muted).padding(.horizontal, 8)
            }
            if let folder = browsingFolder {
                HStack {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Button("Open in Terminal") { changeDirectory(to: folder) }
                        .buttonStyle(TerminalActionStyle())
                        .help("Open current folder in Terminal (\(shortcuts.label(.paletteOpenCurrentFolder)))")
                }
                .font(.caption.monospaced())
                .foregroundStyle(muted)
                .padding(.horizontal, 8)
            }
            if workflow == nil && !session.paletteFoldersOnly && browsingFolder == nil {
                HStack(spacing: 18) {
                    filterButton("Directories", prefix: "dirs:", shortcut: .paletteDirectories)
                    filterButton("Actions", prefix: "actions:", shortcut: .paletteActions)
                }
                .padding(.horizontal, 8)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(muted)
                    .textSelection(.enabled)
            }
            if let loadingAction { TerminalProgress(label: loadingAction).padding(6) }
            if workflow?.isConversationSearch == true && conversationSearchIncomplete {
                Text("Some agents’ saved conversations could not be loaded.").font(.caption).foregroundStyle(muted)
            }
            if !results.isEmpty {
                resultList
            } else if workflow == nil && (snapshot == nil || findingPaths) {
                TerminalProgress(label: "Finding folders…").padding(6)
            } else if workflow?.isConversationSearch != true || loadingAction == nil {
                Text(workflow?.emptyMessage ?? (browsingFolder != nil && session.paletteQuery.isEmpty ? "No subfolders" : "No matches"))
                    .foregroundStyle(muted).padding(6)
            }
            if workflow?.isClipboardHistory == true {
                HStack {
                    Text("\(shortcuts.label(.paletteActivate)) Paste or Copy")
                    Spacer()
                    Button("Copy") { useClipboardSelection(paste: false) }
                        .disabled(selectedID == nil)
                        .help(shortcuts.label(.clipboardCopy))
                    Button("Delete") { deleteClipboardSelection() }
                        .disabled(selectedID == nil)
                        .help(shortcuts.label(.clipboardDelete))
                    Button("Clear History") { clipboard.clear() }
                        .disabled(clipboard.entries.isEmpty)
                        .help(shortcuts.label(.clipboardClear))
                }
                .buttonStyle(TerminalActionStyle())
                .font(.caption)
                .foregroundStyle(muted)
            } else if let selected = results.first(where: { $0.id == selectedID }) {
                Rectangle().fill(appearance.rule).frame(height: 1)
                Text(selected.kind == .directory
                    ? "\(shortcuts.label(.paletteActivate)) Open in Terminal  ·  \(shortcuts.label(.paletteParent)) Parent  ·  \(shortcuts.label(.paletteBrowse)) Browse"
                    : "\(shortcuts.label(.palettePrevious)) \(shortcuts.label(.paletteNext)) Select  ·  \(shortcuts.label(.paletteActivate)) \(workflow?.isConversationSearch == true ? "Open" : "Activate")")
                    .font(.caption.monospaced())
                    .foregroundStyle(muted)
            }

        }
        .font(appearance.font(at: 12))
        .padding(14)
        .frame(maxWidth: 575)
        .padding(.horizontal, 14)
        .background(appearance.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(appearance.rule).allowsHitTesting(false) }
        .shadow(radius: 18, y: 7)
        .padding(.top, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Color.black.opacity(0.46).onTapGesture { session.closePalette() } }
        .task { await loadIndex() }
        .task(id: searchInput) {
            await refreshResults()
        }
        .onAppear {
            session.paletteKeyDown = handleKey
            searchFocused = true
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { session.didFocus() }
        }
        .onChange(of: session.pendingPaletteAction, initial: true) { _, action in
            guard let action, let payload = Self.actions.first(where: { $0.0 == action })?.1,
                  let item = rootActions.first(where: { $0.id == "action:\(payload)" })
            else { return }
            session.pendingPaletteAction = nil
            let origin = session.paletteOrigin
            // Let folder-mode changes finish resetting the palette before starting a workflow.
            Task { @MainActor in
                guard session.canUsePalette, session.paletteVisible, session.paletteOrigin === origin else { return }
                if let workflow {
                    session.paletteQuery = workflow.rootQuery
                    self.workflow = nil
                    sourceID = UUID()
                }
                guard beginActivation(item) else { return }
                activateAction(item)
            }
        }
        .onChange(of: clipboard.revision) { _, _ in
            if workflow?.isClipboardHistory == true { sourceID = UUID() }
        }
        .onChange(of: updates.available?.version) { _, _ in
            if workflow == nil { sourceID = UUID() }
        }
        .onChange(of: session.paletteFoldersOnly) { _, _ in
            cancelActivation()
            workflow = nil
            sourceID = UUID()
            browsingFolder = nil
            selectedID = nil
            searchFocused = true
        }
        .onDisappear {
            session.paletteKeyDown = nil
            cancelActivation()
            workflow = nil
        }
    }

    private func applyFilter(_ prefix: String) {
        session.paletteQuery = prefix + " " + parsedQuery().query
        searchFocused = true
    }

    private func filterButton(_ title: String, prefix: String, shortcut: VultoShortcut) -> some View {
        Button(title) {
            applyFilter(prefix)
        }
        .buttonStyle(.plain)
        .foregroundStyle(session.paletteQuery.hasPrefix(prefix) ? appearance.accent : muted)
        .help("\(title) (\(shortcuts.label(shortcut)))")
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
                                    .foregroundStyle(item.kind == .directory ? appearance.accent : muted)
                                    .frame(width: 18)
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(item.subtitle)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: workflow?.isConversationSearch == true ? 210 : nil, alignment: .trailing)
                                    .font(appearance.font(at: 10))
                                    .foregroundStyle(item.id == selectedID ? foreground : muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .background {
                                if item.id == selectedID {
                                    RoundedRectangle(cornerRadius: 5).fill(appearance.selection)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(item.id == selectedID ? .isSelected : [])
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
        let directory = session.workingDirectory
        let index = WindowSession.paletteIndex
        let worker = Task.detached(priority: .userInitiated) { index.load(cwd: directory, actions: [], includeFiles: false) }
        let loaded = await worker.value
        guard !Task.isCancelled else { return }
        snapshot = loaded
        sourceID = UUID()
    }

    private func refreshResults() async {
        let input = searchInput
        if let workflow {
            if workflow.isClipboardHistory {
                let terms = input.query.split(whereSeparator: \.isWhitespace)
                let matches = clipboard.entries.filter { entry in
                    terms.allSatisfy { term in
                        entry.title.localizedCaseInsensitiveContains(term)
                            || entry.kind.localizedCaseInsensitiveContains(term)
                            || entry.searchText.localizedCaseInsensitiveContains(term)
                    }
                }
                publish(matches.map {
                    PaletteItem(id: $0.id.uuidString, title: $0.title, subtitle: $0.kind, kind: .action, payload: $0.id.uuidString)
                }, for: input)
                return
            }
            let items = workflow.items
            let history = workflow.history
            let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let conversationRows = workflow.isConversationSearch ? conversations : nil
            let matches = await Self.background {
                if let conversationRows { return ConversationRow.search(conversationRows, query: query) }
                if let history {
                    return PaletteHistory.search(history.entries, query: query, cwd: history.cwd, worktree: history.worktree).map {
                        let directory = $0.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath }
                        let status = $0.exitStatus.map { "Exit \($0)" }
                        return PaletteItem(id: $0.command, title: $0.command,
                                           subtitle: [directory, status].compactMap { $0 }.joined(separator: " · "),
                                           kind: .command, payload: $0.command)
                    }
                }
                return PaletteSearch(limit: -1).search(query: query, items: items)
            }
            guard !Task.isCancelled, input == searchInput else { return }
            publish(matches, for: input)
            return
        }
        let items = rootActions + (snapshot?.items ?? [])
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
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch shortcuts.matching(in: .palette, event) {
        case .paletteDismiss:
            guard !event.isARepeat else { return true }
            if let workflow {
                let rootQuery = workflow.rootQuery
                cancelActivation()
                self.workflow = nil
                sourceID = UUID()
                results = []
                selectedID = nil
                error = nil
                session.paletteQuery = rootQuery
                searchFocused = true
            } else {
                session.closePalette()
            }
        case .paletteNext: moveSelection(1)
        case .palettePrevious: moveSelection(-1)
        case .paletteBrowse:
            guard appliedSearch == searchInput,
                  let selected = results.first(where: { $0.id == selectedID }), selected.kind == .directory
            else { return false }
            if !event.isARepeat { browse(selected.payload) }
        case .paletteParent:
            guard appliedSearch == searchInput else { return false }
            let selected = results.first { $0.id == selectedID && $0.kind == .directory }
            guard let path = browsingFolder ?? selected?.payload else { return false }
            if !event.isARepeat { browse(URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent().path) }
        case .clipboardCopy, .clipboardDelete, .clipboardClear:
            guard workflow?.isClipboardHistory == true else { return false }
            if !event.isARepeat {
                if shortcuts.matches(.clipboardCopy, event) { useClipboardSelection(paste: false) }
                else if shortcuts.matches(.clipboardDelete, event) { deleteClipboardSelection() }
                else { clipboard.clear() }
            }
        case .paletteActivate:
            if !event.isARepeat { activateSelected() }
        case .paletteOpenCurrentFolder:
            guard let folder = browsingFolder else { return false }
            if !event.isARepeat { changeDirectory(to: folder) }
        case .paletteInsert:
            if !event.isARepeat { activateSelected(external: true) }
        case .paletteDirectories, .paletteActions:
            guard workflow == nil, !session.paletteFoldersOnly, browsingFolder == nil else { return false }
            if !event.isARepeat { applyFilter(shortcuts.matches(.paletteDirectories, event) ? "dirs:" : "actions:") }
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
        guard session.canUsePalette, session.paletteVisible, let terminal = session.paletteOrigin?.terminal,
              session.terminal === terminal, appliedSearch == searchInput
        else { return }
        if let workflow, workflow.isConversationSearch {
            guard !external else { return }
            error = nil
            workflow.select(item)
            return
        }
        guard beginActivation(item) else { return }
        if let workflow {
            guard !external else { return }
            workflow.select(item)
            return
        }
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
            activateAction(item)
        }
    }

    private func beginActivation(_ item: PaletteItem) -> Bool {
        if activation != nil {
            guard activeItemID != item.id else { return false }
            cancelActivation()
        }
        activeItemID = item.id
        error = nil
        return true
    }

    private func activateAction(_ item: PaletteItem) {
        switch item.payload {
        case "switch-session":
            let sessions = SessionList.shared.sessions
            let items = sessions.map { target in
                PaletteItem(id: target.id.uuidString, title: target.displayName,
                            subtitle: [target.locationLabel, target.workspaceStatus].compactMap { $0 }.joined(separator: " · "),
                            kind: .action, payload: target.id.uuidString)
            }
            showWorkflow(.init(title: "Switch Session", searchHint: "Filter sessions", emptyMessage: "No matching sessions",
                               rootQuery: session.paletteQuery, items: items) { item in
                guard let target = SessionList.shared.sessions.first(where: { $0.id.uuidString == item.payload }) else {
                    error = "This session has closed."
                    return
                }
                session.closePalette(restoreFocus: false)
                target.revealSession()
            })
        case "sidebar", "rename-session", "worktree", "save-layout", "previous-session", "next-session":
            guard let action = Self.actions.first(where: { $0.1 == item.payload })?.0 else { return }
            action.perform(in: session)
        case "open-layout":
            do {
                let layouts = try ProjectLayout.all()
                let items = layouts.map { layout in
                    PaletteItem(id: layout.name, title: layout.name, subtitle: String(layout.tabs.count) + (layout.tabs.count == 1 ? " tab" : " tabs"),
                                kind: .action, payload: layout.name)
                }
                showWorkflow(.init(title: "Open Layout", searchHint: "Filter layouts", emptyMessage: "No saved layouts",
                                   rootQuery: session.paletteQuery, items: items) { item in
                    guard let layout = layouts.first(where: { $0.name == item.payload }), let open = session.openLayoutWindow else { return }
                    do {
                        try layout.checkDirectories()
                        session.closePalette(restoreFocus: false)
                        open(layout.tabs)
                    } catch let failure { error = failure.localizedDescription }
                })
            } catch let failure { error = failure.localizedDescription }
        case "quick-terminal":
            session.closePalette(restoreFocus: false)
            QuickTerminalController.shared.toggle()
        case "shrink-quick-terminal", "expand-quick-terminal":
            session.closePalette()
            let action: VultoShortcut = item.payload == "shrink-quick-terminal" ? .shrinkQuickTerminal : .expandQuickTerminal
            action.perform(in: session)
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
        case "finder":
            insertFinderSelection()
        case "copy-branch":
            copyCurrentBranch()
        case "hold", "restore":
            guard let target = target(requiresPrompt: true) else { return }
            runAction("Waiting for the shell…") { id in
                await edit(.hold(restore: item.payload == "restore"), target: target, activation: id)
            }
        case "server":
            openLocalServer()
        case "scripts":
            discoverProjectCommands()
        case "clipboard":
            clipboard.capture()
            showWorkflow(.init(title: "Clipboard History", searchHint: "Search copied items", emptyMessage: "No matching clipboard items",
                               rootQuery: session.paletteQuery, items: [], isClipboardHistory: true) { item in
                useClipboardEntry(item.id, paste: true)
            })
        case "updates":
            session.closePalette()
            updates.activate()
        case "history":
            searchCommandHistory()
        case "conversations":
            searchConversations()
        default:
            break
        }
    }

    private func useClipboardSelection(paste: Bool) {
        guard appliedSearch == searchInput, let selectedID else { return }
        useClipboardEntry(selectedID, paste: paste)
    }

    private func deleteClipboardSelection() {
        guard appliedSearch == searchInput, let selectedID, let id = UUID(uuidString: selectedID) else { return }
        clipboard.delete(id)
    }

    private func useClipboardEntry(_ id: String, paste: Bool) {
        guard let entry = clipboard.entries.first(where: { $0.id.uuidString == id }) else { return }
        guard clipboard.restore(entry) else {
            error = "Could not restore this clipboard item."
            return
        }
        #if !VULTO_SKIP_GHOSTTY
        let terminal = session.paletteOrigin?.terminal as? GhosttyTerminalSurface
        if paste, entry.items.count == 1, entry.items.first?[.string] != nil, entry.kind == "Text",
           let terminal, session.terminal === terminal {
            session.closePalette(restoreFocus: false)
            terminal.focus()
            terminal.paste(nil)
            return
        }
        #endif
        session.closePalette()
    }

    private func target(requiresPrompt: Bool = false) -> WorkflowTarget? {
        guard let origin = session.paletteOrigin, let terminal = origin.terminal, terminal === session.terminal else {
            error = "The originating terminal is unavailable."
            return nil
        }
        let prompt = terminal.promptRevision
        guard !requiresPrompt || prompt != nil else {
            error = PromptEditResult.unavailable.message
            return nil
        }
        return WorkflowTarget(origin: origin, cwd: terminal.workingDirectory, directoryRevision: terminal.workingDirectoryRevision, prompt: prompt)
    }

    private func liveTerminal(for target: WorkflowTarget, activation id: UUID) -> (any TerminalSurface)? {
        guard !Task.isCancelled, activationID == id, session.paletteVisible, session.paletteOrigin === target.origin,
              target.origin.sessionID == session.id, let terminal = target.origin.terminal, terminal === session.terminal else { return nil }
        guard terminal.workingDirectory == target.cwd, terminal.workingDirectoryRevision == target.directoryRevision else {
            error = "The terminal directory changed. Reopen Quick Open."
            return nil
        }
        return terminal
    }

    private func runAction(_ label: String, perform: @escaping @MainActor (UUID) async -> Void) {
        let id = UUID()
        activationID = id
        loadingAction = label
        activation = Task {
            await perform(id)
            if activationID == id { cancelActivation() }
        }
    }

    private func cancelActivation() {
        activationID = nil
        activeItemID = nil
        activation?.cancel()
        activation = nil
        loadingAction = nil
    }

    private nonisolated static func background<Value: Sendable>(
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func edit(_ request: PromptEdit, target: WorkflowTarget, activation id: UUID) async {
        guard let terminal = liveTerminal(for: target, activation: id), let prompt = target.prompt else { return }
        guard terminal.promptRevision == prompt else {
            error = PromptEditResult.stale.message
            return
        }
        let result = await terminal.editPrompt(request, at: prompt)
        guard liveTerminal(for: target, activation: id) != nil else { return }
        if result == .accepted { session.closePalette() }
        else { error = result.message }
    }

    private func insertFinderSelection() {
        guard let target = target(requiresPrompt: true) else { return }
        runAction("Reading Finder selection…") { id in
            let selection = await Self.background {
                Result {
                    let paths = try FinderSelection.read().map(\.path)
                    guard paths.allSatisfy({ $0.hasPrefix("/") && GhostText.isSafeLine($0) }) else {
                        throw FinderSelection.Failure.unsupported
                    }
                    return paths.map(PaletteIndex.quote).joined(separator: " ")
                }
            }
            guard liveTerminal(for: target, activation: id) != nil else { return }
            switch selection {
            case .success(let arguments):
                await edit(.arguments(arguments), target: target, activation: id)
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    private func copyCurrentBranch() {
        guard let target = target() else { return }
        let cwd = target.cwd
        let index = WindowSession.paletteIndex
        runAction("Reading Git branch…") { id in
            let branch = await Self.background { index.currentBranch(cwd: cwd) }
            guard liveTerminal(for: target, activation: id) != nil else { return }
            switch branch {
            case .named(let name):
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if pasteboard.setString(name, forType: .string) { session.closePalette() }
                else { error = "Could not write the branch to the clipboard." }
            case .detached: error = "This checkout has a detached HEAD."
            case .notRepository: error = "This directory is outside a Git repository."
            case .unavailable: error = "Git could not read the current branch."
            }
        }
    }

    private func showWorkflow(_ list: WorkflowList) {
        workflow = list
        sourceID = UUID()
        results = []
        selectedID = nil
        findingPaths = false
        session.paletteQuery = ""
        searchFocused = true
    }

    private func openLocalServer() {
        guard let target = target() else { return }
        guard let screen = target.origin.terminal?.visibleText() else {
            error = "The terminal screen is unavailable."
            return
        }
        runAction("Looking for local servers…") { id in
            let urls = await Self.background { LocalServerLinks.extract(from: screen) }
            guard liveTerminal(for: target, activation: id) != nil else { return }
            guard let first = urls.first else {
                error = "No local HTTP or HTTPS URL is visible in this terminal."
                return
            }
            let rows = urls.map { url in
                PaletteItem(id: url.absoluteString, title: url.absoluteString, subtitle: "", kind: .action, payload: url.absoluteString)
            }
            showWorkflow(.init(title: "Local servers", searchHint: "Filter URLs", emptyMessage: "No matching URLs",
                               rootQuery: session.paletteQuery, items: rows) { item in
                guard let url = URL(string: item.payload) else { return }
                runAction("Opening browser…") { id in openServer(url, target: target, activation: id) }
            })
            if urls.count == 1 { openServer(first, target: target, activation: id) }
        }
    }

    private func openServer(_ url: URL, target: WorkflowTarget, activation id: UUID) {
        guard liveTerminal(for: target, activation: id) != nil else { return }
        if NSWorkspace.shared.open(url) { session.closePalette(restoreFocus: false) }
        else { error = "Could not open the URL in your browser." }
    }

    private func discoverProjectCommands() {
        guard let target = target(requiresPrompt: true) else { return }
        let cwd = target.cwd
        let index = WindowSession.paletteIndex
        runAction("Reading package scripts…") { id in
            let (result, resolvedCWD) = await Self.background {
                let worktree = index.repositoryRoot(cwd: cwd, bounded: true)
                let resolvedCWD = URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
                return (PackageScripts.discover(from: resolvedCWD, worktree: worktree), resolvedCWD)
            }
            guard let terminal = liveTerminal(for: target, activation: id) else { return }
            guard terminal.promptRevision == target.prompt else {
                error = PromptEditResult.stale.message
                return
            }
            switch result {
            case .success(let project):
                guard let manager = project.managers.first else {
                    error = "The nearest package.json has no supported scripts."
                    return
                }
                let query = session.paletteQuery
                let changeDirectory = resolvedCWD != project.directory
                if project.managers.count == 1 {
                    showScripts(project, manager: manager, changeDirectory: changeDirectory, target: target, rootQuery: query)
                } else {
                    let rows = project.managers.map {
                        PaletteItem(id: $0.rawValue, title: $0.rawValue, subtitle: "", kind: .action, payload: $0.rawValue)
                    }
                    showWorkflow(.init(title: "Conflicting lockfiles. Choose a package manager.", searchHint: "Filter package managers",
                                       emptyMessage: "No matching managers", rootQuery: query, items: rows) { item in
                        guard let chosen = PackageScripts.Manager(rawValue: item.payload) else { return }
                        showScripts(project, manager: chosen, changeDirectory: changeDirectory, target: target, rootQuery: query)
                    })
                }
            case .failure(let failure):
                switch failure {
                case .notFound: error = "No package.json was found."
                case .unreadable: error = "Could not read the nearest package.json."
                case .oversized: error = "The nearest package.json exceeds the 1 MiB limit."
                case .malformed: error = "The nearest package.json contains invalid JSON."
                case .unsupportedManager: error = "This project declares an unsupported package manager."
                case .cancelled: break
                }
            }
        }
    }

    private func showScripts(
        _ project: PackageScripts.Project, manager: PackageScripts.Manager, changeDirectory: Bool,
        target: WorkflowTarget, rootQuery: String
    ) {
        let path = (project.directory as NSString).abbreviatingWithTildeInPath
        let rows = project.scripts.map {
            PaletteItem(id: $0, title: $0, subtitle: path, kind: .command, payload: $0)
        }
        let prefix = changeDirectory ? "cd -- " + PaletteIndex.quote(project.directory) + " && " : ""
        showWorkflow(.init(title: "Package scripts · \(manager.rawValue)", searchHint: "Find a script",
                           emptyMessage: "No matching scripts", rootQuery: rootQuery, items: rows) { item in
            let command = prefix + manager.rawValue + " run " + PaletteIndex.quote(item.payload)
            runAction("Waiting for the shell…") { id in await edit(.command(command), target: target, activation: id) }
        })
    }

    private func searchConversations() {
        let redactor = session.blocks.includingShellSecrets(session.agent.promptRedactor()).includingEnvironment()
        let live = SessionList.shared.sessions.compactMap { target -> ConversationRow? in
            let agent = target.agent
            guard let first = agent.turns.first else { return nil }
            let cwd = agent.directory ?? target.workingDirectory
            let request: AgentSession.ConversationRequest?
            if let agentID = agent.connectedAgent?.id, let sessionID = agent.sessionID, !agent.isHTTP {
                request = .init(agentID: agentID, sessionID: sessionID, cwd: cwd)
            } else {
                request = nil
            }
            return conversationRow(
                title: first.prompt, preview: "", agent: agent.isHTTP ? (agent.selectedModel?.displayName ?? "AI Chat") : agent.agentName,
                cwd: cwd, updatedAt: agent.lastConversationActivity, liveID: target.id, request: request,
                isSaved: request?.agentID == "codex" || request?.agentID == AgentLaunchConfiguration.openCodeID, redactor: redactor
            )
        }
        let liveIDs = Dictionary(live.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        conversations = live
        var savedIDs: Set<String> = []
        conversationSearchIncomplete = false
        browsingFolder = nil
        showWorkflow(.init(title: "Agent conversations", searchHint: "Search by title, agent, or folder",
                           emptyMessage: "No conversations found", rootQuery: session.paletteQuery,
                           items: [], isConversationSearch: true) { item in
            guard let row = conversations.first(where: { $0.item.id == item.id }) else { return }
            openConversation(row)
        })
        let origin = session.paletteOrigin
        runAction("Loading saved conversations…") { id in
            let incomplete = await AgentSession.searchSavedConversations(redactor: redactor) { agent, saved in
                guard activationID == id, session.paletteVisible, session.paletteOrigin === origin else { return }
                let rows = saved.compactMap { entry -> ConversationRow? in
                    let request = AgentSession.ConversationRequest(agentID: agent.id, sessionID: entry.id, cwd: entry.cwd)
                    guard savedIDs.insert(request.resultID).inserted else { return nil }
                    let live = liveIDs[request.resultID]
                    let title = entry.title.isEmpty ? (live?.item.title ?? "") : entry.title
                    return conversationRow(
                        title: title, preview: entry.preview, agent: agent.name, cwd: entry.cwd,
                        updatedAt: entry.updatedAt ?? live?.updatedAt, liveID: live?.liveID, request: request,
                        isSaved: true, redactor: redactor
                    )
                }
                if !rows.isEmpty {
                    let replaced = Set(rows.map { $0.item.id })
                    conversations.removeAll { replaced.contains($0.item.id) }
                    conversations.append(contentsOf: rows)
                    sourceID = UUID()
                }
            }
            guard activationID == id else { return }
            conversationSearchIncomplete = incomplete
        }
    }

    private func conversationRow(
        title: String, preview: String, agent: String, cwd: String, updatedAt: Date?, liveID: UUID?,
        request: AgentSession.ConversationRequest?, isSaved: Bool = false, redactor: SecretRedactor
    ) -> ConversationRow {
        let title = redactor.redact(title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let preview = redactor.redact(preview).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let directory = redactor.redact((cwd as NSString).abbreviatingWithTildeInPath)
        let caption = redactor.redact(agent) + " · " + directory
        let id = request?.resultID ?? liveID?.uuidString ?? ""
        let item = PaletteItem(id: id, title: title.isEmpty ? (preview.isEmpty ? "Untitled conversation" : preview) : title,
                               subtitle: caption, kind: .action, payload: id)
        return ConversationRow(item: item, liveID: liveID, request: request, preview: preview, isSaved: isSaved, updatedAt: updatedAt)
    }

    private func openConversation(_ row: ConversationRow) {
        let sessions = SessionList.shared.sessions
        if row.isSaved, let request = row.request,
           let target = sessions.first(where: { $0.terminalConversation?.resultID == request.resultID && $0.hasRunningAgentTerminal }) {
            session.closePalette(restoreFocus: false)
            target.revealConversation(inTerminal: true)
            return
        }

        if row.isSaved, let request = row.request, let open = session.openAgentWindow,
           AgentSession.nativeResumeCommand(for: request) != nil {
            guard checkConversationDirectory(request.cwd) else { return }
            session.closePalette(restoreFocus: false)
            open(TerminalWindowRequest(id: UUID(), chatDirectory: nil, terminalConversation: request))
            return
        }

        if let target = sessions.first(where: { target in
            if let request = row.request {
                return !target.agent.isHTTP && target.agent.connectedAgent?.id == request.agentID
                    && target.agent.sessionID == request.sessionID
            }
            return target.id == row.liveID
        }) {
            session.closePalette(restoreFocus: false)
            target.revealConversation()
        } else if row.isSaved, let request = row.request, let open = session.openAgentWindow {
            guard checkConversationDirectory(request.cwd) else { return }
            session.closePalette(restoreFocus: false)
            open(TerminalWindowRequest(id: UUID(), chatDirectory: request.cwd, conversation: request))
        } else {
            error = "This conversation has closed."
        }
    }

    private func checkConversationDirectory(_ cwd: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
            error = "This conversation’s working directory is unavailable."
            return false
        }
        return true
    }

    private func searchCommandHistory() {
        guard let target = target(requiresPrompt: true) else { return }
        let cwd = target.cwd
        let index = WindowSession.paletteIndex
        let cache = TerminalAutocomplete.history
        let observed = TerminalAutocomplete.commandObservations
        runAction("Reading command history…") { id in
            let redactor = session.blocks.includingShellSecrets(session.agent.promptRedactor())
            let history = await Self.background {
                let root = index.repositoryRoot(cwd: cwd, bounded: true)
                let imported = await cache.recallSnapshot()
                return Self.historyResults(observed: observed, imported: imported, cwd: cwd, root: root, redactor: redactor)
            }
            guard let terminal = liveTerminal(for: target, activation: id) else { return }
            guard terminal.promptRevision == target.prompt else {
                error = PromptEditResult.stale.message
                return
            }
            showWorkflow(.init(title: "Command history", searchHint: "Find a command",
                               emptyMessage: history.entries.isEmpty ? "No commands available" : "No matching commands",
                               rootQuery: session.paletteQuery, items: [], history: history) { item in
                runAction("Waiting for the shell…") { id in await edit(.command(item.payload), target: target, activation: id) }
            })
        }
    }

    private nonisolated static func historyResults(
        observed: [CommandObservation], imported: [[HistoryCommand]], cwd: String, root: String?, redactor: SecretRedactor
    ) -> HistoryResults {
        func isSafe(_ command: String) -> Bool {
            !command.isEmpty && command.utf8.count <= 1_024 && GhostText.isSafeLine(command)
                && !command.contains(SecretRedactor.placeholder) && !command.contains("\u{fffd}")
                && SecretRedactor.exportedLiterals(in: command).isEmpty
                && !CommandBlockCapture.referencesProtectedFiles(command) && redactor.redact(command) == command
        }

        func safePath(_ value: String?) -> String? {
            guard let value, value.hasPrefix("/"), GhostText.isSafeLine(value),
                  !value.contains(SecretRedactor.placeholder), redactor.redact(value) == value else { return nil }
            return value
        }

        var records: [PaletteHistory.Entry] = []
        for entry in observed {
            if Task.isCancelled { break }
            guard isSafe(entry.command) else { continue }
            records.append(.init(command: entry.command, cwd: safePath(entry.cwd), worktree: safePath(entry.worktree),
                                 timestamp: entry.completedAt, exitStatus: entry.exitStatus))
        }
        for file in imported {
            for (offset, entry) in file.enumerated() {
                if Task.isCancelled { break }
                guard isSafe(entry.command) else { continue }
                records.append(.init(command: entry.command, cwd: safePath(entry.cwd), worktree: nil,
                                     timestamp: entry.timestamp, exitStatus: nil, fileOrder: offset - file.count))
            }
        }
        return HistoryResults(entries: records, cwd: cwd, worktree: root)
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
        guard let target = target() else { return }
        let cwd = target.cwd
        let index = WindowSession.paletteIndex
        runAction("Checking Git status…") { id in
            let check = await Self.background {
                Result { try index.cleanForCheckout(cwd: cwd) }
            }
            guard liveTerminal(for: target, activation: id) != nil else { return }
            switch check {
            case .success:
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

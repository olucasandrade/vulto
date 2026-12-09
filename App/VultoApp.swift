import AppKit
import Observation
import VultoAgent
import VultoCore
import VultoPalette
import SwiftUI

enum TerminalDialogRequest {
    case terminalActions(String?, at: CGPoint)
    case selection(String, title: String)
    case providerKey(HTTPProviderPreset)
    case endpoint
    case workspace(WorkspacePrompt)
    case confirm(String, (Bool) -> Void)
}

enum PaneDirection {
    case left, right, up, down

    var vertical: Bool { self == .up || self == .down }
    var leading: Bool { self == .left || self == .up }
}

struct TerminalWindowRequest: Codable, Hashable {
    let id: UUID
    let chatDirectory: String?
    var tabs: [SavedPane]?
    var conversation: AgentSession.ConversationRequest?
    var terminalConversation: AgentSession.ConversationRequest?
}

@MainActor
@Observable
final class WindowSession {
    static let paletteIndex = PaletteIndex(support: VultoPaths.applicationSupport(home: FileManager.default.homeDirectoryForCurrentUser))
    private static let focused = NSMapTable<NSWindow, WindowSession>.weakToWeakObjects()
    private static let windows = NSMapTable<NSView, WindowSession>.weakToWeakObjects()

    static var current: WindowSession? { forWindow(NSApp.keyWindow ?? NSApp.mainWindow) }

    static func forWindow(_ window: NSWindow?) -> WindowSession? {
        let terminalViews = windows.keyEnumerator().allObjects.compactMap { $0 as? NSView }
        if let window {
            let owner = window.sheetParent ?? window
            if let session = focused.object(forKey: owner), session.activityWindow === owner || session.chatWindow === owner { return session }
            return terminalViews.first { $0.window === owner }.flatMap { windows.object(forKey: $0) }
        }
        let available = terminalViews.filter { $0.window?.isVisible == true }
        guard available.count == 1, let view = available.first else { return nil }
        return windows.object(forKey: view)
    }

    let id = UUID()
    let initialDirectory: String?
    let terminalConversation: AgentSession.ConversationRequest?
    let agent = AgentSession()

    init(initialDirectory: String? = nil, windowRequest: TerminalWindowRequest? = nil) {
        terminalConversation = windowRequest?.terminalConversation
        self.initialDirectory = terminalConversation?.cwd ?? windowRequest?.chatDirectory ?? initialDirectory
        panelVisible = windowRequest?.chatDirectory != nil
        agent.activityPane = id
        agent.prepareConversation(windowRequest?.conversation)
    }

    var customName = ""
    private var branch: String?
    @ObservationIgnored private var branchRead: Task<Void, Never>?
    @ObservationIgnored fileprivate weak var workspace: TerminalWorkspace?
    @ObservationIgnored fileprivate weak var tab: TerminalLayout?
    @ObservationIgnored var openLayoutWindow: (([SavedPane]) -> Void)?
    func openWorktree(_ directory: String) { workspace?.add(directory: directory) }
    var isWorkspaceSession: Bool { workspace != nil }
    @ObservationIgnored var moveBetweenQuickTabs: ((Int) -> Void)?
    var canMoveBetweenTabs: Bool { isWorkspaceSession || moveBetweenQuickTabs != nil }

    func moveBetweenTabs(by offset: Int) {
        if let moveBetweenQuickTabs {
            moveBetweenQuickTabs(offset)
            return
        }
        guard let workspace, let index = workspace.tabs.firstIndex(where: { $0 === workspace.selected }) else { return }
        workspace.select(workspace.tabs[(index + offset + workspace.tabs.count) % workspace.tabs.count])
    }
    var displayName: String {
        if !customName.isEmpty { return customName }
        let folder = URL(fileURLWithPath: workingDirectory).lastPathComponent
        return folder.isEmpty ? workingDirectory : folder
    }
    var locationLabel: String { branch ?? (workingDirectory as NSString).abbreviatingWithTildeInPath }
    var workspaceStatus: String? {
        if !agent.permissions.isEmpty { return "Needs approval" }
        if let attention = SessionList.shared.attention[id], case .waiting(let kind) = attention.status {
            return kind == .approval ? "Needs approval" : "Needs reply"
        }
        if agent.activeTurn != nil { return "Agent working" }
        if let block = blocks.blocks.first, block.result == nil { return "Command running" }
        return nil
    }

    func saveProject(named name: String) throws {
        guard let workspace else { throw SessionWorkspaceError("The session has closed.") }
        let tabs = workspace.tabs.map { $0.root.saved(ratios: $0.ratios) }
        try ProjectLayout(name: name, tabs: tabs).save()
    }

    func closeWorkspaceTab() -> Bool {
        guard let tab, let workspace else { return false }
        return workspace.close(tab)
    }

    func revealSession() {
        if !hasDialog, let item = SessionList.shared.attention[id] {
            revealActivity(item)
            return
        }
        bringForward { [weak self] in
            guard let self else { return }
            didFocus()
            guard !hasDialog else { return }
            if !agent.permissions.isEmpty {
                openAgent()
                approvalFocus += 1
            } else if panelVisible { openAgent() }
            else { terminal?.focus() }
        }
    }

    var hasRunningAgentTerminal: Bool {
        #if VULTO_SKIP_GHOSTTY
        false
        #else
        (terminal as? GhosttyTerminalSurface)?.isRunningCommand == true
        #endif
    }

    func revealConversation(inTerminal: Bool = false) {
        bringForward { [weak self] in
            guard let self else { return }
            didFocus()
            guard !hasDialog else { return }
            closePalette(restoreFocus: false)
            modelPickerVisible = false
            if inTerminal { terminal?.focus() }
            else {
                openAgent()
                if !agent.permissions.isEmpty { approvalFocus += 1 }
            }
        }
    }

    func didFocus() {
        SessionList.shared.focusedID = id
        if let window = (terminal as? NSView)?.window { Self.focused.setObject(self, forKey: window) }
    }
    let blocks = CommandBlockCapture()
    var commitRequest: CommitDraftRequest?
    private(set) var dialog: TerminalDialogRequest?
    private(set) var dialogInChatWindow = false
    private(set) var dialogID = UUID()
    var hasDialog: Bool { dialog != nil || commitRequest != nil }
    var panelVisible = false
    private(set) var chatWindow: NSWindow?
    var agentHeight: CGFloat = 240
    var modelPickerVisible = false
    var paletteVisible = false
    var paletteFoldersOnly = false
    var paletteQuery = ""
    var pendingPaletteAction: VultoShortcut?
    private(set) var paletteOrigin: PaletteOrigin?
    var agentDraft = ""
    var agentFocus = 0
    var approvalFocus = 0
    var terminalAppearance = TerminalAppearance()
    private var dismissedFailure: UUID?
    private var promptDirectory: String?
    @ObservationIgnored var paletteKeyDown: ((NSEvent) -> Bool)?
    @ObservationIgnored var newWindow: (() -> Void)?
    @ObservationIgnored var openAgentWindow: ((TerminalWindowRequest) -> Void)?
    @ObservationIgnored var openSettings: (() -> Void)?
    @ObservationIgnored var split: ((PaneDirection) -> Void)?
    @ObservationIgnored var closePane: (() -> Bool)?
    @ObservationIgnored var newTab: (() -> Void)?
    @ObservationIgnored var revealQuickTab: ((@escaping () -> Void) -> Void)?
    @ObservationIgnored private var saveDirectory: Task<Void, Never>?
    @ObservationIgnored weak var terminal: (any TerminalSurface)?

    @MainActor
    final class PaletteOrigin {
        let sessionID: UUID
        weak var terminal: (any TerminalSurface)?

        init(sessionID: UUID, terminal: (any TerminalSurface)?) {
            self.sessionID = sessionID
            self.terminal = terminal
        }
    }

    var workingDirectory: String {
        promptDirectory ?? terminal?.workingDirectory ?? initialDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    var activityWindow: NSWindow? { (terminal as? NSView)?.window }

    var canUsePalette: Bool {
        guard let window = activityWindow, window.isVisible else { return false }
        let quickTerminal = QuickTerminalController.shared
        return quickTerminal.window !== window || quickTerminal.isPresented
    }

    func attachTerminal(_ view: NSView & TerminalSurface) {
        guard terminal !== view else { return }
        terminal = view
        Self.windows.setObject(self, forKey: view)
        SessionList.shared.register(self)
        ActivityIndicatorController.shared.register(self)
    }

    func detachTerminal(_ view: NSView & TerminalSurface) {
        guard terminal === view else { return }
        chatWindow?.close()
        closePalette(restoreFocus: false)
        Self.windows.removeObject(forKey: view)
        terminal = nil
        branchRead?.cancel()
        SessionList.shared.remove(self)
        ActivityIndicatorController.shared.unregister(self)
        dismissDialog(restoreFocus: false)
        agent.disconnect()
    }

    func revealActivity(_ item: ActivityState.Item) {
        guard let window = activityWindow else { return }
        let focus = { [weak self, weak window] in
            guard let self, let window, activityWindow === window else { return }
            didFocus()
            guard !hasDialog else { return }
            closePalette(restoreFocus: false)
            modelPickerVisible = false
            switch item.id.source {
            case .terminal, .terminalAgent:
                terminal?.focus()
            case .chat:
                openAgent()
                if item.status == .waiting(.approval) { approvalFocus += 1 }
            }
        }
        bringForward(focus)
    }

    private func bringForward(_ focus: @escaping () -> Void) {
        guard let window = activityWindow else { return }
        NSApp.activate()
        if let revealQuickTab { revealQuickTab(focus) }
        else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            if let tab { workspace?.select(tab, focus: false) }
            window.makeKeyAndOrderFront(nil)
            focus()
        }
    }

    func recordDirectory(_ directory: String) {
        branchRead?.cancel()
        let index = Self.paletteIndex
        branchRead = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { index.currentBranch(cwd: directory) }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .named(let name): self?.branch = name
            case .detached: self?.branch = "Detached HEAD"
            default: self?.branch = nil
            }
        }
        guard promptDirectory != directory else { return }
        branch = nil
        promptDirectory = directory
        let previous = saveDirectory
        saveDirectory = Task.detached(priority: .utility) {
            await previous?.value
            index.recordDirectory(directory)
        }
    }

    func togglePalette(foldersOnly: Bool = false) {
        guard let terminal, canUsePalette else { return }
        didFocus()
        if paletteVisible && paletteFoldersOnly == foldersOnly {
            closePalette()
        } else {
            if !paletteVisible { paletteOrigin = PaletteOrigin(sessionID: id, terminal: terminal) }
            paletteQuery = ""
            paletteFoldersOnly = foldersOnly
            paletteVisible = true
        }
    }

    func closePalette(restoreFocus: Bool = true) {
        let origin = paletteOrigin
        paletteOrigin = nil
        pendingPaletteAction = nil
        paletteVisible = false
        if restoreFocus {
            DispatchQueue.main.async { [weak self] in
                guard let self, !paletteVisible, let terminal = origin?.terminal, self.terminal === terminal else { return }
                terminal.focus()
            }
        }
    }

    var failedCommand: CommandBlock? {
        guard let block = blocks.blocks.first, block.cwd == promptDirectory,
              block.result?.isFailure == true, dismissedFailure != block.id
        else { return nil }
        return block
    }

    var latestFailure: CommandBlock? {
        blocks.blocks.first { $0.result?.isFailure == true }
    }

    func presentDialog(_ value: TerminalDialogRequest) {
        if case .confirm(_, let cancel) = dialog { cancel(false) }
        dialogID = UUID()
        dialogInChatWindow = chatWindow?.isKeyWindow == true
        dialog = value
        (dialogInChatWindow ? chatWindow : activityWindow)?.makeFirstResponder(nil)
    }

    func dismissDialog(approved: Bool = false, restoreFocus: Bool = true) {
        let previous = dialog
        let wasInChatWindow = dialogInChatWindow
        dialog = nil
        dialogInChatWindow = false
        if case .confirm(_, let completion) = previous { completion(approved) }
        if restoreFocus {
            if let terminal = terminal as? NSView, terminal.window?.firstResponder === terminal { return }
            if panelVisible || wasInChatWindow { agentFocus += 1 }
            else { DispatchQueue.main.async { [weak self] in self?.terminal?.focus() } }
        }
    }

    func openAgent() {
        if let chatWindow {
            NSApp.activate()
            if chatWindow.isMiniaturized { chatWindow.deminiaturize(nil) }
            chatWindow.makeKeyAndOrderFront(nil)
            agentFocus += 1
            return
        }
        didFocus()
        panelVisible = true
        agentFocus += 1
    }

    func togglePanel() {
        if panelVisible {
            minimizeChat()
        } else {
            openAgent()
        }
    }

    func minimizeChat() {
        modelPickerVisible = false
        if let chatWindow {
            chatWindow.miniaturize(nil)
        } else {
            panelVisible = false
            DispatchQueue.main.async { [weak self] in self?.terminal?.focus() }
        }
    }

    func openDedicatedChat() {
        guard activityWindow != nil else { return }
        if chatWindow == nil {
            closePalette(restoreFocus: false)
            modelPickerVisible = false
            panelVisible = false
            let window = DedicatedChatWindow(session: self)
            chatWindow = window
            Self.focused.setObject(self, forKey: window)
            window.onClose = { [weak self] in
                guard let self else { return }
                if dialogInChatWindow { dismissDialog(restoreFocus: false) }
                modelPickerVisible = false
                chatWindow = nil
            }
        }
        openAgent()
    }

    func focusChatTerminal() {
        if chatWindow != nil {
            bringForward { [weak self] in self?.terminal?.focus() }
        } else {
            terminal?.focus()
        }
    }

    func dismissFailure() {
        dismissedFailure = failedCommand?.id
    }

    func askAboutFailure() {
        guard let block = latestFailure, let result = block.result, let status = result.exitStatus else { return }
        if agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            agentDraft = "Why did this command fail with exit code \(status)? Suggest what to try next."
        }
        agent.attachOutput(result.output, command: block.command)
        dismissedFailure = block.id
        openAgent()
    }
}

@MainActor
private indirect enum Pane {
    case terminal(WindowSession)
    case split(Pane, Pane, below: Bool, id: UUID)

    func saved(ratios: [UUID: CGFloat]) -> SavedPane {
        switch self {
        case .terminal(let session):
            return .shell(directory: session.workingDirectory, name: session.customName, chat: session.panelVisible)
        case .split(let a, let b, let below, let id):
            return .split(first: a.saved(ratios: ratios), second: b.saved(ratios: ratios),
                          below: below, ratio: ratios[id] ?? 0.5)
        }
    }

    static func restore(_ pane: SavedPane, request: TerminalWindowRequest?, ratios: inout [UUID: CGFloat]) -> Pane {
        switch pane {
        case .shell(let directory, let name, let chat):
            let session = WindowSession(initialDirectory: directory, windowRequest: request)
            session.customName = name
            session.panelVisible = chat
            return .terminal(session)
        case .split(let a, let b, let below, let ratio):
            let id = UUID()
            ratios[id] = min(max(ratio, 0.01), 0.99)
            return .split(restore(a, request: request, ratios: &ratios),
                          restore(b, request: nil, ratios: &ratios), below: below, id: id)
        }
    }

    func replacing(_ session: WindowSession, with replacement: Pane) -> Pane {
        switch self {
        case .terminal(let current): return current === session ? replacement : self
        case .split(let first, let second, let below, let id):
            return .split(first.replacing(session, with: replacement), second.replacing(session, with: replacement), below: below, id: id)
        }
    }

    func removing(_ session: WindowSession) -> Pane? {
        switch self {
        case .terminal(let current): return current === session ? nil : self
        case .split(let first, let second, let below, let id):
            let left = first.removing(session)
            let right = second.removing(session)
            if let left, let right { return .split(left, right, below: below, id: id) }
            return left ?? right
        }
    }

    struct Placement: Identifiable {
        let session: WindowSession
        let frame: CGRect
        var id: UUID { session.id }
    }

    struct DividerPlacement: Identifiable {
        let id: UUID
        let parent: CGRect
        let position: CGPoint
        let below: Bool
        var length: CGFloat { below ? parent.width : parent.height }
    }

    func placements(in frame: CGRect) -> [Placement] {
        geometry(in: frame, ratios: [:]).panes
    }

    func geometry(in frame: CGRect, ratios: [UUID: CGFloat]) -> (panes: [Placement], dividers: [DividerPlacement]) {
        switch self {
        case .terminal(let session):
            return ([Placement(session: session, frame: frame)], [])
        case .split(let first, let second, let below, let id):
            let ratio = ratios[id] ?? 0.5
            let length = max(0, (below ? frame.height : frame.width) - 1)
            let leadingLength = (length * ratio).rounded(.down)
            let trailingLength = length - leadingLength
            let leading = CGRect(origin: frame.origin, size: CGSize(
                width: below ? frame.width : leadingLength,
                height: below ? leadingLength : frame.height
            ))
            let trailing = CGRect(
                x: below ? frame.minX : leading.maxX + 1,
                y: below ? leading.maxY + 1 : frame.minY,
                width: below ? frame.width : trailingLength,
                height: below ? trailingLength : frame.height
            )
            let divider = DividerPlacement(
                id: id, parent: frame, position: CGPoint(
                    x: below ? frame.midX : leading.maxX + 0.5,
                    y: below ? leading.maxY + 0.5 : frame.midY
                ), below: below
            )
            let left = first.geometry(in: leading, ratios: ratios)
            let right = second.geometry(in: trailing, ratios: ratios)
            return (left.panes + right.panes, left.dividers + right.dividers + [divider])
        }
    }

}

@MainActor
@Observable
private final class TerminalLayout: Identifiable {
    let id = UUID()
    private(set) var root: Pane
    private(set) var ratios: [UUID: CGFloat] = [:]

    init(windowRequest: TerminalWindowRequest?, initialDirectory: String?, saved: SavedPane? = nil) {
        if let pane = saved {
            var savedRatios: [UUID: CGFloat] = [:]
            root = Pane.restore(pane, request: windowRequest, ratios: &savedRatios)
            ratios = savedRatios
        } else {
            root = .terminal(WindowSession(initialDirectory: initialDirectory, windowRequest: windowRequest))
        }
    }

    func resize(_ divider: Pane.DividerPlacement, by delta: CGFloat) {
        let length = (divider.below ? divider.parent.height : divider.parent.width) - 1
        guard length > 1 else { return }
        let distance = length * (ratios[divider.id] ?? 0.5) + delta
        let minimum = min(length * 0.3, divider.below ? 90 : 140)
        ratios[divider.id] = min(max(distance, minimum), length - minimum) / length
    }

    func split(_ session: WindowSession, direction: PaneDirection) {
        let original = Pane.terminal(session)
        let next = Pane.terminal(WindowSession(initialDirectory: session.workingDirectory))
        let id = UUID()
        let split = direction.leading ? Pane.split(next, original, below: direction.vertical, id: id)
            : Pane.split(original, next, below: direction.vertical, id: id)
        root = root.replacing(session, with: split)
    }

    func close(_ session: WindowSession) -> Bool {
        guard let remaining = root.removing(session) else { return false }
        root = remaining
        let ids = Set(remaining.geometry(in: .zero, ratios: [:]).dividers.map(\.id))
        ratios = ratios.filter { ids.contains($0.key) }
        let next = remaining.placements(in: .zero).first?.session
        DispatchQueue.main.async { next?.terminal?.focus() }
        return true
    }
}

@MainActor
@Observable
private final class TerminalWorkspace {
    var tabs: [TerminalLayout]
    var selected: TerminalLayout

    init(request: TerminalWindowRequest?) {
        let restored = request?.tabs?.map { TerminalLayout(windowRequest: nil, initialDirectory: nil, saved: $0) } ?? []
        let first = restored.first ?? TerminalLayout(windowRequest: request, initialDirectory: nil)
        tabs = restored.isEmpty ? [first] : restored
        selected = first
    }

    func select(_ tab: TerminalLayout, focus: Bool = true) {
        selected = tab
        guard focus else { return }
        DispatchQueue.main.async { [weak self] in
            guard self?.selected === tab, let session = tab.root.placements(in: .zero).first?.session else { return }
            session.didFocus()
            if session.panelVisible { session.openAgent() } else { session.terminal?.focus() }
        }
    }

    func add(directory: String) {
        let tab = TerminalLayout(windowRequest: nil, initialDirectory: directory)
        tabs.append(tab)
        select(tab)
    }

    func close(_ tab: TerminalLayout) -> Bool {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else { return false }
        tabs.remove(at: index)
        if selected === tab { select(tabs[min(index, tabs.count - 1)]) }
        return true
    }

    var sessions: [WindowSession] { tabs.flatMap { $0.root.placements(in: .zero).map(\.session) } }
}

private struct WorkspaceWindow: View {
    @State private var workspace: TerminalWorkspace
    @AppStorage("showSessionSidebar") private var showSidebar = false

    init(request: TerminalWindowRequest?) { _workspace = State(initialValue: TerminalWorkspace(request: request)) }

    var body: some View {
        let active = workspace.selected.root.placements(in: .zero).first?.session
        let appearance = active?.terminalAppearance ?? TerminalAppearance()
        HStack(spacing: 0) {
            if showSidebar {
                SessionSidebar(appearance: appearance, sessions: workspace.sessions) {
                    if let active { workspace.add(directory: active.workingDirectory) }
                }
                Divider()
            }
            VStack(spacing: 0) {
                if !showSidebar && workspace.tabs.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(workspace.tabs) { tab in
                                Button(tab.root.placements(in: .zero).first?.session.displayName ?? "Terminal") {
                                    workspace.select(tab)
                                }
                                .buttonStyle(TerminalActionStyle(quiet: workspace.selected !== tab))
                                .accessibilityAddTraits(workspace.selected === tab ? .isSelected : [])
                            }
                        }.padding(4)
                    }.font(appearance.font).background(appearance.panel).foregroundStyle(appearance.foreground)
                }
                ZStack {
                    ForEach(workspace.tabs) { tab in
                        let selected = workspace.selected === tab
                        TerminalWindow(workspace: workspace, tab: tab)
                            .opacity(selected ? 1 : 0)
                            .allowsHitTesting(selected)
                            .accessibilityHidden(!selected)
                    }
                }
            }
        }
        .frame(minWidth: 840, minHeight: 520)
        .onAppear { workspace.select(workspace.selected) }
    }
}

struct TerminalWindow: View {
    let isQuickTerminal: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.quickTerminalTab) private var quickTerminalTab
    fileprivate var workspace: TerminalWorkspace?
    @State private var layout: TerminalLayout
    @Environment(\.openSettings) private var openSettings

    init(isQuickTerminal: Bool = false, windowRequest: TerminalWindowRequest? = nil, initialDirectory: String? = nil) {
        self.isQuickTerminal = isQuickTerminal
        _layout = State(initialValue: TerminalLayout(windowRequest: windowRequest, initialDirectory: initialDirectory))
    }

    fileprivate init(workspace: TerminalWorkspace, tab: TerminalLayout) {
        self.workspace = workspace
        isQuickTerminal = false
        _layout = State(initialValue: tab)
    }

    var body: some View {
        GeometryReader { geometry in
            let panes = layout.root.geometry(in: CGRect(origin: .zero, size: geometry.size), ratios: layout.ratios)
            let placements = panes.panes
            let appearance = placements.first?.session.terminalAppearance ?? TerminalAppearance()
            ZStack(alignment: .topLeading) {
                appearance.background.overlay(appearance.foreground.opacity(0.12))
                // Stable leaf IDs keep the existing Ghostty views and PTYs alive as the layout changes.
                ForEach(placements) { placement in
                    let session = placement.session
                    MainWindowView(showsQuickTerminalHide: isQuickTerminal && session === placements.first?.session)
                        .environment(session)
                        .environment(\.terminalTabSelected, workspace.map { $0.selected === layout } ?? (quickTerminalTab?.selected ?? true))
                        .frame(width: placement.frame.width, height: placement.frame.height)
                        .clipped()
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .onAppear {
                            session.openSettings = isQuickTerminal ? QuickTerminalController.shared.openSettings : { openSettings() }
                            let open = openWindow
                            let quickTerminal = isQuickTerminal
                            session.openAgentWindow = { request in
                                if quickTerminal { QuickTerminalController.shared.presentChatWindow(request) }
                                else { open(id: "terminal", value: request) }
                            }
                            session.workspace = workspace
                            session.tab = layout
                            if let workspace {
                                session.newTab = { [weak session, weak workspace] in
                                    if let session { workspace?.add(directory: session.workingDirectory) }
                                }
                                session.openLayoutWindow = { tabs in
                                    open(id: "terminal", value: TerminalWindowRequest(id: UUID(), chatDirectory: nil, tabs: tabs))
                                }
                            }
                            session.split = { [weak layout, weak session] direction in
                                if let session { layout?.split(session, direction: direction) }
                            }
                            let closeQuickTab = quickTerminalTab?.close
                            session.closePane = { [weak layout, weak session, weak workspace] in
                                guard let session else { return false }
                                if layout?.close(session) == true { return true }
                                if let layout, let workspace { return workspace.close(layout) }
                                return closeQuickTab?() == true
                            }
                            if let quickTerminalTab {
                                session.moveBetweenQuickTabs = quickTerminalTab.move
                                session.newTab = { [weak session] in
                                    if let session { quickTerminalTab.add(session.workingDirectory) }
                                }
                            }
                        }
                        .onDisappear {
                            session.split = nil
                            session.closePane = nil
                        }
                }
                ForEach(panes.dividers) { divider in
                    TerminalResizeHandle(
                        vertical: !divider.below, length: divider.length, appearance: appearance,
                        label: divider.below ? "Resize terminal panes vertically" : "Resize terminal panes horizontally"
                    ) { delta in
                        layout.resize(divider, by: delta)
                    }
                    .frame(width: divider.below ? divider.length : 9, height: divider.below ? 9 : divider.length)
                    .position(divider.position)
                }
            }
        }
        .environment(\.isQuickTerminal, isQuickTerminal)
        .onChange(of: quickTerminalTab?.selected) { _, selected in
            guard selected == true, let quickTerminalTab else { return }
            if QuickTerminalController.shared.focusRevealedTab(quickTerminalTab.id) { return }
            guard let session = layout.root.placements(in: .zero).first?.session else { return }
            session.didFocus()
            if session.panelVisible { session.openAgent() }
            else { session.terminal?.focus() }
        }
        .onAppear {
            guard !isQuickTerminal else { return }
            let open = openWindow
            let settings = openSettings
            QuickTerminalController.shared.openTerminal = { open(id: "terminal") }
            QuickTerminalController.shared.openChatWindow = { open(id: "terminal", value: $0) }
            QuickTerminalController.shared.openSettings = { settings() }
        }
    }
}

extension VultoShortcut {
    @MainActor
    func available(in session: WindowSession) -> Bool {
        switch self {
        case .sidebar, .worktree, .saveLayout, .openLayout: session.isWorkspaceSession
        case .previousSession, .nextSession: session.canMoveBetweenTabs
        case .shrinkQuickTerminal, .expandQuickTerminal:
            session.activityWindow != nil && session.activityWindow === QuickTerminalController.shared.window
        default: true
        }
    }

    @MainActor
    func perform(in session: WindowSession) {
        guard available(in: session) else { return }
        switch self {
        case .agent: session.togglePanel()
        case .ask: session.openAgent()
        case .failedCommand: session.askAboutFailure()
        case .dismissFailure: session.dismissFailure()
        case .openActivity: ActivityIndicatorController.shared.openFromMenu()
        case .quickTerminal: QuickTerminalController.shared.toggle()
        case .shrinkQuickTerminal, .expandQuickTerminal:
            QuickTerminalController.shared.resizeExtent(by: self == .expandQuickTerminal ? 24 : -24)
        case .palette: session.togglePalette()
        case .folderSearch: session.togglePalette(foldersOnly: true)
        case .settings: session.openSettings?()
        case .window: session.newWindow?()
        case .chatWindow: session.openDedicatedChat()
        case .closeChat: session.minimizeChat()
        case .tab: session.newTab?()
        case .closeTerminal:
            if session.paletteVisible { session.closePalette(restoreFocus: false) }
            #if !VULTO_SKIP_GHOSTTY
            (session.terminal as? GhosttyTerminalSurface)?.requestShortcutClose()
            #else
            if session.closePane?() != true { session.activityWindow?.close() }
            #endif
        case .terminalActions:
            #if !VULTO_SKIP_GHOSTTY
            if let view = session.terminal as? GhosttyTerminalSurface {
                view.showTerminalActions(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            }
            #endif
        case .splitRight: session.split?(.right)
        case .splitDown: session.split?(.down)
        case .previousSession, .nextSession:
            session.closePalette(restoreFocus: false)
            session.moveBetweenTabs(by: self == .nextSession ? 1 : -1)
        case .sidebar:
            session.closePalette()
            let defaults = UserDefaults.standard
            defaults.set(!defaults.bool(forKey: "showSessionSidebar"), forKey: "showSessionSidebar")
        case .worktree, .renameSession, .saveLayout:
            session.closePalette(restoreFocus: false)
            let prompt: WorkspacePrompt = switch self {
            case .worktree: .worktree
            case .renameSession: .rename
            default: .saveLayout
            }
            session.presentDialog(.workspace(prompt))
        case .checkUpdates: ReleaseUpdates.shared.activate()
        case .switchSession, .openLayout, .home, .root, .commit, .finder, .copyBranch, .hold, .server, .scripts,
             .history, .searchConversations, .clipboardHistory:
            if !session.paletteVisible || session.paletteFoldersOnly { session.togglePalette() }
            session.pendingPaletteAction = self
        default: break
        }
    }
}

private struct VultoCommands: Commands {
    @AppStorage("showSessionSidebar") private var showSidebar = false
    @Environment(\.openWindow) private var openWindow
    @State private var updates = ReleaseUpdates.shared

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsLink { Text("Settings…") }
                .vultoShortcut(.settings)
        }
        CommandGroup(after: .appInfo) {
            Button(updates.available.map { "Download Vulto \($0.version)…" } ?? "Check for Updates…") { updates.activate() }
                .vultoShortcut(.checkUpdates)
        }
        CommandGroup(replacing: .newItem) {
            Button(VultoShortcut.window.title) { openWindow(id: "terminal") }
                .vultoShortcut(.window)
        }
        CommandMenu("Vulto") {
            Toggle("Session Sidebar", isOn: Binding(get: { showSidebar }, set: { _ in perform(.sidebar) }))
                .vultoShortcut(.sidebar)
            Button(VultoShortcut.openActivity.title) { ActivityIndicatorController.shared.openFromMenu() }
                .vultoShortcut(.openActivity)
            Button(VultoShortcut.quickTerminal.title) { QuickTerminalController.shared.toggle() }
                .vultoShortcut(.quickTerminal)
            ForEach(menuActions) { action in
                Button(action == .tab && showSidebar ? "New Session" : action.title) { perform(action) }
                    .vultoShortcut(action, enabled: action != .ask)
            }
        }
    }

    private var menuActions: [VultoShortcut] {
        [.tab, .switchSession, .renameSession, .previousSession, .nextSession, .worktree, .saveLayout, .openLayout,
         .closeTerminal, .splitRight, .splitDown, .terminalActions, .agent, .ask, .failedCommand, .dismissFailure, .palette, .folderSearch,
         .searchConversations, .clipboardHistory]
    }

    private func perform(_ shortcut: VultoShortcut) {
        guard let session = WindowSession.current, !session.hasDialog else { return }
        if let window = NSApp.keyWindow, session.chatWindow === window {
            if shortcut == .closeTerminal { window.performClose(nil) }
            return
        }
        shortcut.perform(in: session)
    }
}

@main
struct VultoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup("Vulto", id: "terminal", for: TerminalWindowRequest.self) { request in
            WorkspaceWindow(request: request.wrappedValue)
        }
        .commands { VultoCommands() }

        Settings { SettingsView() }
            .commandsRemoved()
    }
}

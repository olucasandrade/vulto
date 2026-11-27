import AppKit
import Observation
import RaioAgent
import RaioCore
import RaioPalette
import SwiftUI

enum TerminalDialogRequest {
    case terminalActions(String?, at: CGPoint)
    case selection(String, title: String)
    case providerKey(HTTPProviderPreset)
    case endpoint
    case confirm(String, (Bool) -> Void)
}

enum PaneDirection {
    case left, right, up, down

    var vertical: Bool { self == .up || self == .down }
    var leading: Bool { self == .left || self == .up }
}

@MainActor
@Observable
final class WindowSession {
    static let paletteIndex = PaletteIndex(support: RaioPaths.applicationSupport(home: FileManager.default.homeDirectoryForCurrentUser))
    private static weak var tabOrigin: NSWindow?
    private static let focused = NSMapTable<NSWindow, WindowSession>.weakToWeakObjects()
    private static let windows = NSMapTable<NSView, WindowSession>.weakToWeakObjects()

    static var current: WindowSession? { forWindow(NSApp.keyWindow ?? NSApp.mainWindow) }

    static func forWindow(_ window: NSWindow?) -> WindowSession? {
        let terminalViews = windows.keyEnumerator().allObjects.compactMap { $0 as? NSView }
        if let window {
            let owner = window.sheetParent ?? window
            return focused.object(forKey: owner) ?? terminalViews.first { $0.window === owner }.flatMap { windows.object(forKey: $0) }
        }
        let available = terminalViews.filter { $0.window?.isVisible == true }
        guard available.count == 1, let view = available.first else { return nil }
        return windows.object(forKey: view)
    }

    let id = UUID()
    let initialDirectory: String?
    let agent = AgentSession()

    init(initialDirectory: String? = nil) { self.initialDirectory = initialDirectory }

    func didFocus() {
        if let window = (terminal as? NSView)?.window { Self.focused.setObject(self, forKey: window) }
    }
    let blocks = CommandBlockCapture()
    var commitRequest: CommitDraftRequest?
    private(set) var dialog: TerminalDialogRequest?
    var hasDialog: Bool { dialog != nil || commitRequest != nil }
    var panelVisible = false
    var agentHeight: CGFloat = 240
    var modelPickerVisible = false
    var paletteVisible = false
    var paletteFoldersOnly = false
    var paletteQuery = ""
    var agentDraft = ""
    var agentFocus = 0
    var terminalAppearance = TerminalAppearance()
    private var dismissedFailure: UUID?
    private var promptDirectory: String?
    @ObservationIgnored var paletteKeyDown: ((NSEvent) -> Bool)?
    @ObservationIgnored var newWindow: (() -> Void)?
    @ObservationIgnored var openSettings: (() -> Void)?
    @ObservationIgnored var split: ((PaneDirection) -> Void)?
    @ObservationIgnored var closePane: (() -> Bool)?
    @ObservationIgnored var newTab: (() -> Void)?
    @ObservationIgnored private var saveDirectory: Task<Void, Never>?
    @ObservationIgnored weak var terminal: (any TerminalSurface)?

    var workingDirectory: String {
        promptDirectory ?? terminal?.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    func attachTerminal(_ view: NSView & TerminalSurface) {
        terminal = view
        Self.windows.setObject(self, forKey: view)
    }

    func recordDirectory(_ directory: String) {
        guard promptDirectory != directory else { return }
        promptDirectory = directory
        let previous = saveDirectory
        let index = Self.paletteIndex
        saveDirectory = Task.detached(priority: .utility) {
            await previous?.value
            index.recordDirectory(directory)
        }
    }

    func requestTab(openWindow: () -> Void) {
        let current = (terminal as? NSView)?.window
        Self.tabOrigin = current?.tabbingMode == .disallowed ? nil : current
        openWindow()
    }

    static func attachPendingTab(_ window: NSWindow) {
        guard let origin = tabOrigin, origin !== window else { return }
        tabOrigin = nil
        origin.addTabbedWindow(window, ordered: .above)
    }

    func togglePalette(foldersOnly: Bool = false) {
        if paletteVisible && paletteFoldersOnly == foldersOnly {
            closePalette()
        } else {
            paletteQuery = ""
            paletteFoldersOnly = foldersOnly
            paletteVisible = true
        }
    }

    func closePalette(restoreFocus: Bool = true) {
        paletteVisible = false
        if restoreFocus { DispatchQueue.main.async { [weak self] in self?.terminal?.focus() } }
    }

    var failedCommand: CommandBlock? {
        guard let block = blocks.blocks.first, block.cwd == promptDirectory,
              let status = block.result?.exitStatus, status != 0, dismissedFailure != block.id
        else { return nil }
        return block
    }

    var latestFailure: CommandBlock? {
        blocks.blocks.first { block in
            block.result?.exitStatus.map { $0 != 0 } == true
        }
    }

    func presentDialog(_ value: TerminalDialogRequest) {
        if case .confirm(_, let cancel) = dialog { cancel(false) }
        dialog = value
        (terminal as? NSView)?.window?.makeFirstResponder(nil)
    }

    func dismissDialog(approved: Bool = false, restoreFocus: Bool = true) {
        let previous = dialog
        dialog = nil
        if case .confirm(_, let completion) = previous { completion(approved) }
        if restoreFocus {
            if let terminal = terminal as? NSView, terminal.window?.firstResponder === terminal { return }
            if panelVisible { agentFocus += 1 }
            else { DispatchQueue.main.async { [weak self] in self?.terminal?.focus() } }
        }
    }

    func openAgent() {
        panelVisible = true
        agentFocus += 1
    }

    func togglePanel() {
        if panelVisible {
            modelPickerVisible = false
            panelVisible = false
            DispatchQueue.main.async { [weak self] in self?.terminal?.focus() }
        } else {
            openAgent()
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

private indirect enum Pane {
    case terminal(WindowSession)
    case split(Pane, Pane, below: Bool, id: UUID)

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
private final class TerminalLayout {
    private(set) var root = Pane.terminal(WindowSession())
    private(set) var ratios: [UUID: CGFloat] = [:]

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

struct TerminalWindow: View {
    fileprivate static let minimumSize = CGSize(width: 840, height: 520)
    var isQuickTerminal = false
    @Environment(\.openWindow) private var openWindow
    @State private var layout = TerminalLayout()
    @Environment(\.openSettings) private var openSettings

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
                    MainWindowView()
                        .environment(session)
                        .frame(width: placement.frame.width, height: placement.frame.height)
                        .clipped()
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .onAppear {
                            session.openSettings = isQuickTerminal ? QuickTerminalController.shared.openSettings : { openSettings() }
                            session.split = { [weak layout, weak session] direction in
                                if let session { layout?.split(session, direction: direction) }
                            }
                            session.closePane = { [weak layout, weak session] in
                                guard let session else { return false }
                                return layout?.close(session) == true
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
        .frame(minWidth: isQuickTerminal ? 400 : Self.minimumSize.width,
               minHeight: isQuickTerminal ? 225 : Self.minimumSize.height)
        .background {
            if !isQuickTerminal { TerminalWindowSizer() }
        }
        .environment(\.isQuickTerminal, isQuickTerminal)
        .onAppear {
            guard !isQuickTerminal else { return }
            let open = openWindow
            let settings = openSettings
            QuickTerminalController.shared.openTerminal = { open(id: "terminal") }
            QuickTerminalController.shared.openSettings = { settings() }
        }
    }
}

private struct TerminalWindowSizer: NSViewRepresentable {
    func makeNSView(context: Context) -> SizingView { SizingView() }

    func updateNSView(_ nsView: SizingView, context: Context) {}

    final class SizingView: NSView {
        private weak var sizedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Wait for SwiftUI to apply the window's initial position and any saved frame.
            DispatchQueue.main.async { [weak self] in self?.sizeWindow() }
        }

        private func sizeWindow() {
            guard let window, sizedWindow !== window, let screen = window.screen ?? NSScreen.main else { return }
            sizedWindow = window
            let initial = TerminalWindow.minimumSize
            let current = window.contentLayoutRect.size
            // A restored frame can have a user-selected size. Only expand the scene's default.
            guard window.tabbedWindows == nil, abs(current.width - initial.width) <= 1,
                  abs(current.height - initial.height) <= 1 else { return }
            let visible = screen.visibleFrame
            let width = min(visible.width, max(window.frame.width, (visible.width * 0.72).rounded()))
            let height = min(visible.height, max(window.frame.height, (visible.height * 0.72).rounded()))
            window.setFrame(CGRect(
                x: min(max(window.frame.midX - width / 2, visible.minX), visible.maxX - width),
                y: min(max(window.frame.midY - height / 2, visible.minY), visible.maxY - height),
                width: width, height: height
            ), display: true)
        }
    }
}

enum RaioShortcut: String {
    case agent = "l"
    case ask = "k"
    case palette = "p"
    case folderSearch = "o"
    case agentMode = "a"
    case settings = "s"
    case window = "n"
    case tab = "t"
    case splitRight = "d"
    case splitDown
    case failedCommand

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 36 || event.keyCode == 76 {
            switch modifiers {
            case .command: self = .agentMode
            case .control: self = .failedCommand
            default: return nil
            }
            return
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if modifiers == [.command, .shift] {
            if key == "a" || (key.isEmpty && event.keyCode == 0) { self = .failedCommand }
            else if key == "d" { self = .splitDown }
            else { return nil }
        } else {
            guard modifiers == .command else { return nil }
            self.init(rawValue: key)
        }
    }

    @MainActor
    func perform(in session: WindowSession) {
        switch self {
        case .agent: session.togglePanel()
        case .ask, .agentMode: session.openAgent()
        case .failedCommand: session.askAboutFailure()
        case .palette: session.togglePalette()
        case .folderSearch: session.togglePalette(foldersOnly: true)
        case .settings: session.openSettings?()
        case .window: session.newWindow?()
        case .tab: session.newTab?()
        case .splitRight: session.split?(.right)
        case .splitDown: session.split?(.down)
        }
    }
}

private struct RaioCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsLink { Text("Settings…") }
                .keyboardShortcut("s", modifiers: .command)
        }
        CommandMenu("Raio") {
            Button("Toggle Agent") { perform(.agent) }
                .keyboardShortcut("l", modifiers: .command)
            Button("Ask AI") { perform(.ask) }
            Button("Ask Why It Failed") { perform(.failedCommand) }
                .keyboardShortcut("a", modifiers: [.shift, .command])
            Button("Toggle Quick Terminal") { QuickTerminalController.shared.toggle() }
                .keyboardShortcut("`", modifiers: .control)
            Button("Quick Open") { perform(.palette) }
                .keyboardShortcut("p", modifiers: .command)
            Button("Find Folder") { perform(.folderSearch) }
                .keyboardShortcut("o", modifiers: .command)
        }
    }

    private func perform(_ shortcut: RaioShortcut) {
        if let session = WindowSession.current, !session.hasDialog { shortcut.perform(in: session) }
    }
}

@main
struct RaioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Raio", id: "terminal") {
            TerminalWindow()
        }
        .defaultSize(TerminalWindow.minimumSize)
        .commands { RaioCommands() }

        Settings { SettingsView() }
    }
}

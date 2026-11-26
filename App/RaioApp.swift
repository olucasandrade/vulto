import AppKit
import Observation
import RaioCore
import RaioPalette
import SwiftUI

@MainActor
@Observable
final class WindowSession {
    static let paletteIndex = PaletteIndex(support: RaioPaths.applicationSupport(home: FileManager.default.homeDirectoryForCurrentUser))
    private static weak var tabOrigin: NSWindow?
    private static let windows = NSMapTable<NSView, WindowSession>.weakToWeakObjects()

    static var current: WindowSession? { forWindow(NSApp.keyWindow ?? NSApp.mainWindow) }

    static func forWindow(_ window: NSWindow?) -> WindowSession? {
        let terminalViews = windows.keyEnumerator().allObjects.compactMap { $0 as? NSView }
        if let window {
            guard let view = terminalViews.first(where: { $0.window === (window.sheetParent ?? window) }) else { return nil }
            return windows.object(forKey: view)
        }
        let available = terminalViews.filter { $0.window?.isVisible == true }
        guard available.count == 1, let view = available.first else { return nil }
        return windows.object(forKey: view)
    }

    let agent = AgentSession()
    let blocks = CommandBlockCapture()
    var commitRequest: CommitDraftRequest?
    var panelVisible = false
    var paletteVisible = false
    var inlineAskVisible = false
    var paletteQuery = ""
    var agentDraft = ""
    @ObservationIgnored var newTab: (() -> Void)?
    @ObservationIgnored private var priorDirectory: String?
    @ObservationIgnored private var saveDirectory: Task<Void, Never>?
    @ObservationIgnored weak var terminal: (any TerminalSurface)?

    var workingDirectory: String {
        terminal?.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    func attachTerminal(_ view: NSView & TerminalSurface) {
        terminal = view
        Self.windows.setObject(self, forKey: view)
    }

    func recordDirectory(_ directory: String) {
        guard priorDirectory != directory else { return }
        priorDirectory = directory
        let previous = saveDirectory
        let index = Self.paletteIndex
        saveDirectory = Task.detached(priority: .utility) {
            await previous?.value
            index.recordDirectory(directory)
        }
    }

    func requestTab(openWindow: () -> Void) {
        Self.tabOrigin = (terminal as? NSView)?.window
        openWindow()
    }

    static func attachPendingTab(_ window: NSWindow) {
        guard let origin = tabOrigin, origin !== window else { return }
        tabOrigin = nil
        origin.addTabbedWindow(window, ordered: .above)
    }

    func togglePalette() {
        if paletteVisible {
            closePalette()
        } else {
            paletteQuery = ""
            paletteVisible = true
        }
    }

    func closePalette(restoreFocus: Bool = true) {
        paletteVisible = false
        if restoreFocus { DispatchQueue.main.async { [weak self] in self?.terminal?.focus() } }
    }

    func togglePanel() {
        let show = !panelVisible
        if let window = (terminal as? NSView)?.window, let available = window.screen?.visibleFrame {
            var frame = window.frame
            frame.size.width = show ? min(frame.width + 361, available.width) : frame.width - panelExpansion
            if show { panelExpansion = frame.width - window.frame.width }
            frame.origin.x = min(frame.minX, available.maxX - frame.width)
            panelVisible = show
            window.setFrame(frame, display: true)
        } else {
            panelVisible = show
        }
        if !show {
            DispatchQueue.main.async { [weak self] in self?.terminal?.focus() }
        }
    }

    @ObservationIgnored private var panelExpansion: CGFloat = 0
}

private struct TerminalWindow: View {
    @State private var session = WindowSession()

    var body: some View {
        MainWindowView()
            .environment(session)
    }
}

enum RaioShortcut: String {
    case agent = "l"
    case ask = "k"
    case palette = "p"

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        self.init(rawValue: key)
    }

    @MainActor
    func perform(in session: WindowSession) {
        switch self {
        case .agent: session.togglePanel()
        case .ask: session.inlineAskVisible = true
        case .palette: session.togglePalette()
        }
    }
}

private struct RaioCommands: Commands {
    var body: some Commands {
        CommandMenu("Raio") {
            Button("Toggle Agent Panel") { perform(.agent) }
                .keyboardShortcut("l", modifiers: .command)
            Button("Inline Ask") { perform(.ask) }
                .keyboardShortcut("k", modifiers: .command)
            Button("Quick Open") { perform(.palette) }
                .keyboardShortcut("p", modifiers: .command)
        }
    }

    private func perform(_ shortcut: RaioShortcut) {
        if let session = WindowSession.current { shortcut.perform(in: session) }
    }
}

@main
struct RaioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Raio", id: "terminal") {
            TerminalWindow()
        }
        .commands { RaioCommands() }

        Settings { SettingsView() }
    }
}

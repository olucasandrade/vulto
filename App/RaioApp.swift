import AppKit
import Observation
import RaioAgent
import RaioCore
import RaioPalette
import SwiftUI

enum TerminalDialogRequest {
    case models
    case providerKey(HTTPProviderPreset)
    case endpoint
    case selection(String, title: String)
    case confirm(String, (Bool) -> Void)
}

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
    private(set) var dialog: TerminalDialogRequest?
    var hasDialog: Bool { dialog != nil || commitRequest != nil }
    var panelVisible = false
    var paletteVisible = false
    var paletteFilesOnly = false
    var paletteQuery = ""
    var agentDraft = ""
    var agentFocus = 0
    var terminalAppearance = TerminalAppearance()
    private var dismissedFailure: UUID?
    private var promptDirectory: String?
    @ObservationIgnored var newTab: (() -> Void)?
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
        Self.tabOrigin = (terminal as? NSView)?.window
        openWindow()
    }

    static func attachPendingTab(_ window: NSWindow) {
        guard let origin = tabOrigin, origin !== window else { return }
        tabOrigin = nil
        origin.addTabbedWindow(window, ordered: .above)
    }

    func togglePalette(filesOnly: Bool = false) {
        if paletteVisible && paletteFilesOnly == filesOnly {
            closePalette()
        } else {
            paletteQuery = ""
            paletteFilesOnly = filesOnly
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
        guard let block = failedCommand, let result = block.result, let status = result.exitStatus else { return }
        if agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            agentDraft = "Why did this command fail with exit code \(status)? Suggest what to try next."
        }
        agent.attachOutput(result.output, command: block.command)
        dismissFailure()
        openAgent()
    }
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
    case fileSearch = "o"
    case agentMode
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
        guard modifiers == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        self.init(rawValue: key)
    }

    @MainActor
    func perform(in session: WindowSession) {
        switch self {
        case .agent: session.togglePanel()
        case .ask, .agentMode: session.openAgent()
        case .failedCommand: session.askAboutFailure()
        case .palette: session.togglePalette()
        case .fileSearch: session.togglePalette(filesOnly: true)
        }
    }
}

private struct RaioCommands: Commands {
    var body: some Commands {
        CommandMenu("Raio") {
            Button("Toggle Agent") { perform(.agent) }
                .keyboardShortcut("l", modifiers: .command)
            Button("Ask Agent") { perform(.ask) }
                .keyboardShortcut("k", modifiers: .command)
            Button("Quick Open") { perform(.palette) }
                .keyboardShortcut("p", modifiers: .command)
            Button("Find File") { perform(.fileSearch) }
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
        .commands { RaioCommands() }

        Settings { SettingsView() }
    }
}

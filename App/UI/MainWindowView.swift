import AppKit
import RaioCore
import SwiftUI

struct MainWindowView: View {
    @Environment(WindowSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var session = session
        return VStack(spacing: 0) {
            TerminalHostView()
            if let block = session.failedCommand { failureAction(block) }
            commandBar
            if session.panelVisible {
                AgentPanelView().background(session.terminalAppearance.background)
                    .transition(.opacity)
            }
        }
        .font(session.terminalAppearance.font)
        .foregroundStyle(session.terminalAppearance.foreground)
        .tint(session.terminalAppearance.foreground)
        .frame(minWidth: 840, minHeight: 520)
        .disabled(session.hasDialog)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.panelVisible)
        .overlay {
            if session.paletteVisible && !session.hasDialog { PaletteView().transition(.opacity) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.paletteVisible)
        .overlay { modal }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.hasDialog)
        .onDisappear {
            session.dismissDialog(restoreFocus: false)
            session.agent.disconnect()
        }
    }

    @ViewBuilder
    private var modal: some View {
        let appearance = session.terminalAppearance
        let close = { session.dismissDialog() }
        if let dialog = session.dialog {
            switch dialog {
            case .models:
                TerminalDialog(appearance: appearance, title: "Models and agents", close: close) {
                    ModelChoicesView(agent: session.agent)
                }
            case .providerKey(let preset):
                TerminalDialog(appearance: appearance, title: preset.displayName + " API Key", close: close) {
                    ProviderKeyView(preset: preset, agent: session.agent, close: close)
                }
            case .endpoint:
                TerminalDialog(appearance: appearance, title: "Custom endpoint", close: close) {
                    CustomEndpointView(agent: session.agent, close: close)
                }
            case .selection(let selection, let title):
                TerminalDialog(appearance: appearance, title: title, close: close) {
                    ScrollView {
                        Text(selection).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 155)
                    Button("Attach to Agent") {
                        session.dismissDialog(restoreFocus: false)
                        if session.agent.attachSelection(selection, title: title) { session.openAgent() }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .confirm(let title, _):
                TerminalDialog(appearance: appearance, title: title, close: close) {
                    HStack {
                        Button("Cancel", action: close)
                        Spacer()
                        Button("Allow") { session.dismissDialog(approved: true) }
                    }
                }
            }
        } else if let request = session.commitRequest {
            let dismiss = {
                session.commitRequest = nil
                DispatchQueue.main.async { session.terminal?.focus() }
            }
            TerminalDialog(appearance: appearance, title: "Commit message", close: dismiss) {
                CommitDraftView(request: request, close: dismiss)
            }
            .onAppear { (session.terminal as? NSView)?.window?.makeFirstResponder(nil) }
        }
    }

    private var commandBar: some View {
        HStack(spacing: 16) {
            Button { session.togglePalette() } label: { Text("Quick Open  ⌘P") }
                .help("Search files and terminal actions")
            Spacer(minLength: 0)
            if session.panelVisible {
                Button(action: session.togglePanel) { Text("Terminal  Esc") }
                    .help("Return to Terminal")
            } else {
                Button(action: session.openAgent) { Text("Ask AI  ⌘↩") }
                    .help("Open the agent prompt")
            }
            SettingsLink {
                Image(systemName: "gearshape")
                    .accessibilityLabel("Settings")
            }
            .help("Open Settings (⌘,)")
        }
        .buttonStyle(TerminalActionStyle())
        .padding(.horizontal, 18)
        .frame(height: max(34, session.terminalAppearance.fontSize + 17))
        .background(session.terminalAppearance.background)
        .overlay(alignment: .top) { terminalRule }
    }

    private func failureAction(_ block: CommandBlock) -> some View {
        HStack(spacing: 10) {
            if let status = block.result?.exitStatus {
                Text("exit \(status)").opacity(0.64)
            }
            Text(block.command).lineLimit(1)
            Spacer(minLength: 8)
            Button(action: session.askAboutFailure) { Text("Ask why it failed  ⌃↩") }
                .help("Draft an agent prompt with this command’s output")
            Button(action: session.dismissFailure) {
                Image(systemName: "xmark")
            }
            .opacity(0.64)
            .accessibilityLabel("Dismiss suggestion")
        }
        .buttonStyle(TerminalActionStyle())
        .padding(.horizontal, 18)
        .frame(height: max(34, session.terminalAppearance.fontSize + 17))
        .background(session.terminalAppearance.background)
        .overlay(alignment: .top) { terminalRule }
    }

    private var terminalRule: some View {
        Rectangle().fill(session.terminalAppearance.foreground.opacity(0.14)).frame(height: 1)
    }

}

struct TerminalHostView: NSViewRepresentable {
    @Environment(WindowSession.self) private var session

    #if !RAIO_SKIP_GHOSTTY
    @Environment(\.openWindow) private var openWindow

    func makeNSView(context: Context) -> GhosttyTerminalSurface {
        let view = GhosttyTerminalSurface(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalSurface, context: Context) {
        session.attachTerminal(nsView)
        let action = openWindow
        nsView.openWindow = { action(id: "terminal") }
        let current = session
        let newTab = { [weak current] in current?.requestTab { action(id: "terminal") } }
        nsView.openTab = { newTab() }
        nsView.onWindowAttached = { WindowSession.attachPendingTab($0) }
        nsView.onPrompt = { [weak current] in current?.recordDirectory($0) }
        nsView.onScreenAtPrompt = { [weak current] in current?.blocks.promptAppeared(screen: $0) }
        nsView.onCommandStart = { [weak current] command, cwd in
            guard let current else { return }
            current.blocks.started(command, cwd: cwd, redactor: current.agent.promptRedactor())
        }
        nsView.onCommandFinish = { [weak current] status, screen in
            current?.blocks.completed(status: status, screen: screen)
        }
        nsView.onAttachSelection = { [weak current] selection in
            guard let current else { return }
            let redactor = current.blocks.includingShellSecrets(current.agent.promptRedactor())
            current.presentDialog(.selection(String(redactor.redact(selection).prefix(24_000)), title: "Terminal selection"))
        }
        nsView.onConfirmation = { [weak current] title, completion in
            guard let current else { completion(false); return }
            current.presentDialog(.confirm(title, completion))
        }
        nsView.onAppearance = { [weak current] appearance in current?.terminalAppearance = appearance }
        nsView.nextCommandContext = { [weak current] cwd in
            (current?.blocks.blocks.first(where: { $0.cwd == cwd }), Self.isInGitRepository(cwd))
        }
        let appearance = nsView.terminalAppearance
        if current.terminalAppearance != appearance {
            DispatchQueue.main.async { [weak current, weak nsView] in
                if let nsView { current?.terminalAppearance = nsView.terminalAppearance }
            }
        }
        nsView.modelCompletion = { [weak current] prefix, cwd in
            guard let current else { return nil }
            return await current.agent.suggestCommand(prefix: prefix, cwd: cwd, capture: current.blocks)
        }
        session.newTab = { newTab() }
    }

    private static func isInGitRepository(_ cwd: String) -> Bool {
        var directory = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return true }
            let parent = directory.deletingLastPathComponent()
            if parent == directory { return false }
            directory = parent
        }
        return false
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalSurface, coordinator: ()) {
        nsView.destroySurface()
    }
    #else
    func makeNSView(context: Context) -> PlaceholderTerminalSurface {
        let view = PlaceholderTerminalSurface(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        session.attachTerminal(view)
        return view
    }

    func updateNSView(_ nsView: PlaceholderTerminalSurface, context: Context) {}
    #endif
}

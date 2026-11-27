import AppKit
import RaioComplete
import RaioCore
import SwiftUI

struct MainWindowView: View {
    @Environment(WindowSession.self) private var session

    var body: some View {
        @Bindable var session = session
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                BlockOverlay().background(session.terminalAppearance.background)
                TerminalHostView()
            }
            if let block = session.failedCommand { failureAction(block) }
            commandBar
            if session.panelVisible {
                AgentPanelView().background(session.terminalAppearance.background)
            }
        }
        .font(session.terminalAppearance.font)
        .foregroundStyle(session.terminalAppearance.foreground)
        .tint(session.terminalAppearance.foreground)
        .frame(minWidth: 840, minHeight: 520)
        .overlay {
            if session.paletteVisible {
                PaletteView()
                    .font(.body)
                    .foregroundStyle(.primary)
                    .tint(.accentColor)
            }
        }
        .onDisappear { session.agent.disconnect() }
        .sheet(item: $session.commitRequest) { request in
            CommitDraftView(request: request)
                .font(.body)
                .foregroundStyle(.primary)
                .tint(.accentColor)
        }
    }

    private var commandBar: some View {
        HStack(spacing: 16) {
            if let suggestion = session.commandSuggestion {
                let text = suggestion.prefix.isEmpty ? suggestion.command : "…" + suggestion.suffix
                Button {
                    _ = session.terminal?.acceptCompletion()
                } label: {
                    HStack(spacing: 8) {
                        Text("Suggestion")
                            .foregroundStyle(session.terminalAppearance.foreground.opacity(0.64))
                        Text(text).lineLimit(1).truncationMode(.tail)
                        Text("⇥").foregroundStyle(session.terminalAppearance.foreground.opacity(0.64))
                    }
                }
                .help("Insert suggested command (Tab)")
                .accessibilityLabel("Insert \(text)")
            }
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
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .frame(height: max(31, session.terminalAppearance.fontSize + 14))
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
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .frame(height: max(31, session.terminalAppearance.fontSize + 14))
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
            if current.agent.attachSelection(selection, title: "Terminal selection", redactor: redactor) {
                current.openAgent()
            }
        }
        nsView.onAppearance = { [weak current] appearance in current?.terminalAppearance = appearance }
        nsView.onSuggestion = { [weak current] suggestion in current?.commandSuggestion = suggestion }
        nsView.nextCommand = { [weak current] cwd in
            GhostText.nextCommand(
                after: current?.blocks.blocks.first(where: { $0.cwd == cwd }),
                inGitRepository: Self.isInGitRepository(cwd)
            )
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

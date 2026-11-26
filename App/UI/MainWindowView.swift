import AppKit
import RaioCore
import SwiftUI

struct MainWindowView: View {
    @Environment(WindowSession.self) private var session

    var body: some View {
        @Bindable var session = session
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                BlockOverlay()
                TerminalHostView()
            }
            if let block = session.failedCommand {
                failureAction(block)
            }
            if session.panelVisible {
                Divider()
                AgentPanelView()
                    .frame(idealHeight: 278, maxHeight: 310)
            }
        }
        .frame(minWidth: 840, minHeight: 520)
        .overlay {
            if session.paletteVisible {
                PaletteView()
            }
        }
        .onDisappear { session.agent.disconnect() }
        .sheet(item: $session.commitRequest) { request in
            CommitDraftView(request: request)
        }
    }

    private func failureAction(_ block: CommandBlock) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Text(block.command)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button(action: session.askAboutFailure) {
                Label("Ask why it failed", systemImage: "sparkle")
            }
            .help("Draft an agent prompt with this command’s output (⌃↩)")
            Text("⌃↩")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Button(action: session.dismissFailure) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss suggestion")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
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
        nsView.modelCompletion = { [weak current] prefix, cwd in
            guard let current else { return nil }
            return await current.agent.suggestCommand(prefix: prefix, cwd: cwd, capture: current.blocks)
        }
        session.newTab = { newTab() }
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

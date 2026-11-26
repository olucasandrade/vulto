import AppKit
import SwiftUI

struct MainWindowView: View {
    @Environment(WindowSession.self) private var session

    var body: some View {
        @Bindable var session = session
        return HStack(spacing: 0) {
            BlockOverlay()
            TerminalHostView()
            if session.panelVisible {
                Divider()
                AgentPanelView()
                    .frame(width: 360)
            }
        }
        .frame(minWidth: 840, minHeight: 520)
        .overlay {
            if session.paletteVisible {
                PaletteView()
            }
        }
        .sheet(isPresented: sheetBinding) {
            InlineAskView()
        }
        .sheet(item: $session.commitRequest) { request in
            CommitDraftView(request: request)
        }
    }

    private var sheetBinding: Binding<Bool> {
        Binding(
            get: { session.inlineAskVisible },
            set: { session.inlineAskVisible = $0 }
        )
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
            await current?.agent.suggestCommand(prefix: prefix, cwd: cwd)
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

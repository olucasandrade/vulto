import AppKit
import VultoCore
import SwiftUI

struct MainWindowView: View {
    var showsQuickTerminalHide = false
    var chatOnly = false
    @Environment(WindowSession.self) private var session
    @Environment(\.isQuickTerminal) private var isQuickTerminal
    @State private var shortcuts = ShortcutSettings.shared
    @State private var updates = ReleaseUpdates.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .font(session.terminalAppearance.font)
            .foregroundStyle(session.terminalAppearance.foreground)
            .tint(session.terminalAppearance.accent)
            .disabled(showsDialog)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.panelVisible)
            .overlayPreferenceValue(ModelButtonAnchor.self) { anchor in
                if session.modelPickerVisible, let anchor, !showsDialog, chatOnly || !session.paletteVisible {
                    ModelDropdown(anchor: anchor)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: session.modelPickerVisible)
            .overlay {
                if !chatOnly, session.paletteVisible, !showsDialog { PaletteView().transition(.opacity) }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.paletteVisible)
            .overlay { if showsDialog { modal } }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsDialog)
    }

    private var showsDialog: Bool {
        (session.dialog != nil && session.dialogInChatWindow == chatOnly) || (!chatOnly && session.commitRequest != nil)
    }

    @ViewBuilder
    private var content: some View {
        if chatOnly {
            AgentPanelView(isDetached: true)
                .environment(\.vultoShortcutsEnabled, !session.modelPickerVisible)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            terminalContent
        }
    }

    private var terminalContent: some View {
        GeometryReader { geometry in
            let maximum = max(0, geometry.size.height - 94)
            let minimum = min(maximum, 144)
            let appearance = session.terminalAppearance
            VStack(spacing: 0) {
                commandBar
                TerminalHostView()
                    .padding(.horizontal, appearance.theme == nil ? 0 : 15)
                    .padding(.top, isQuickTerminal || appearance.theme == nil ? 0 : 10)
                    .background(appearance.background)
                if let block = session.failedCommand { failureAction(block) }
                if session.panelVisible {
                    TerminalResizeHandle(
                        vertical: false, length: geometry.size.width, appearance: session.terminalAppearance,
                        label: "Resize AI Chat"
                    ) { delta in
                        let current = min(max(session.agentHeight, minimum), maximum)
                        session.agentHeight = min(max(current - delta, minimum), maximum)
                    }
                    .frame(height: 9)
                    .background(appearance.panel)
                    AgentPanelView()
                        .environment(\.vultoShortcutsEnabled, !session.paletteVisible && !session.modelPickerVisible)
                        .frame(height: min(max(session.agentHeight, minimum), maximum))
                        .clipped()
                        .background(session.terminalAppearance.background)
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private var modal: some View {
        let appearance = session.terminalAppearance
        let close = { session.dismissDialog() }
        if let dialog = session.dialog, session.dialogInChatWindow == chatOnly {
            switch dialog {
            case .terminalActions(let selection, let point):
                terminalMenu(at: point, selection: selection)
            case .providerKey(let preset):
                TerminalDialog(appearance: appearance, title: preset.displayName + " API Key", close: close) {
                    ProviderKeyView(preset: preset, agent: session.agent, close: close)
                }
            case .workspace(let prompt):
                TerminalDialog(appearance: appearance, title: prompt.title, close: close) {
                    WorkspacePromptView(prompt: prompt, session: session)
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
                    .vultoShortcut(.confirmDialog)
                }
            case .confirm(let title, _):
                TerminalDialog(appearance: appearance, title: title, close: close) {
                    HStack {
                        Button("Cancel", action: close)
                        Spacer()
                        Button("Allow") { session.dismissDialog(approved: true) }
                            .vultoShortcut(.allowDialog)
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

    private func terminalMenu(at point: CGPoint, selection: String?) -> some View {
        GeometryReader { geometry in
            let width = max(0, min(255, geometry.size.width - 16))
            let height = CGFloat(terminalActions.count + (selection == nil ? 0 : 1))
                * max(32, session.terminalAppearance.fontSize + 16) + 12
            let shape = RoundedRectangle(cornerRadius: 9)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { session.dismissDialog() }
                VStack(alignment: .leading, spacing: 3) {
                    if let selection {
                        Button {
                            session.dismissDialog(restoreFocus: false)
                            if session.agent.attachSelection(selection, title: "Terminal selection") { session.openAgent() }
                        } label: {
                            HStack {
                                Text("Attach Selection to AI")
                                Spacer()
                                Text(shortcuts.label(.attachSelection)).opacity(0.62)
                            }
                        }
                    }
                    ForEach(terminalActions) { action in
                        Button {
                            session.dismissDialog(restoreFocus: false)
                            action.perform(in: session)
                        } label: {
                            HStack {
                                Text(action.title)
                                Spacer()
                                Text(shortcuts.label(action)).opacity(0.62)
                            }
                        }
                    }
                }
                .padding(6)
                .buttonStyle(TerminalActionStyle(quiet: true))
                .frame(width: width)
                .background(session.terminalAppearance.background, in: shape)
                .overlay { shape.strokeBorder(session.terminalAppearance.foreground.opacity(0.22)) }
                .shadow(color: .black.opacity(0.38), radius: 12, y: 4)
                .offset(x: max(8, min(point.x, geometry.size.width - width - 8)),
                        y: max(8, min(point.y, geometry.size.height - height - 8)))
            }
        }
        .transition(.opacity)
    }

    private let terminalActions: [VultoShortcut] = [.tab, .window, .splitRight, .splitDown]

    private var commandBar: some View {
        let appearance = session.terminalAppearance
        let directory = (session.workingDirectory as NSString).abbreviatingWithTildeInPath
        return HStack(spacing: 6) {
            Button { session.togglePalette() } label: {
                commandLabel("Quick Open", icon: "magnifyingglass", shortcut: shortcuts.label(.palette))
            }
            .layoutPriority(1)
            .help("Search folders and terminal actions (\(shortcuts.label(.palette)))")
            Spacer(minLength: 6)
            Text(directory)
                .font(appearance.font(at: 11))
                .foregroundStyle(appearance.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(session.workingDirectory)
                .accessibilityLabel("Working directory")
                .accessibilityValue(session.workingDirectory)
            Spacer(minLength: 0)
            if let update = updates.available {
                Button { updates.activate() } label: {
                    commandLabel("Update", icon: "arrow.down.circle", shortcut: shortcuts.label(.checkUpdates))
                }
                .layoutPriority(1)
                .help("Download Vulto \(update.version) (\(shortcuts.label(.checkUpdates)))")
            }
            if session.panelVisible {
                Button(action: session.togglePanel) {
                    commandLabel("Terminal", icon: "terminal", shortcut: shortcuts.label(.closeChat))
                }
                .layoutPriority(1)
                .help("Return to Terminal (\(shortcuts.label(.closeChat)))")
            } else {
                Button(action: session.openAgent) {
                    commandLabel("Ask AI", icon: "sparkle", shortcut: shortcuts.label(.ask, includingAlternates: false))
                }
                .layoutPriority(1)
                .help("Open the agent prompt (\(shortcuts.label(.ask)))")
            }
            Button { session.openSettings?() } label: {
                Text(Image(systemName: "gearshape"))
                    .fixedSize()
                    .accessibilityLabel("Settings")
            }
            .layoutPriority(1)
            .help("Open Settings (\(shortcuts.label(.settings)))")
            if showsQuickTerminalHide {
                QuickTerminalMinimizeButton(appearance: appearance)
            }
        }
        .buttonStyle(TerminalActionStyle(quiet: true))
        .padding(.horizontal, 12)
        .font(appearance.font(at: 11))
        .frame(height: max(34, appearance.fontSize + 17))
        .background(appearance.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(appearance.rule).frame(height: 1)
                .allowsHitTesting(false)
        }
    }

    private func commandLabel(_ title: String, icon: String, shortcut: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Image(systemName: icon)) \(title)")
                TerminalShortcutHint(keys: shortcut).accessibilityHidden(true)
            }
            Text(Image(systemName: icon))
                .fixedSize()
        }
        .lineLimit(1)
        .accessibilityLabel(title)
    }

    private func failureAction(_ block: CommandBlock) -> some View {
        HStack(spacing: 10) {
            if let status = block.result?.exitStatus {
                Text("exit \(status)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.foreground.opacity(0.09), in: Capsule())
            }
            Text(block.command).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button(action: session.askAboutFailure) {
                commandLabel("Ask why it failed", icon: "sparkle", shortcut: shortcuts.label(.failedCommand, includingAlternates: false))
            }
            .help("Draft an agent prompt with this command’s output (\(shortcuts.label(.failedCommand)))")
            Button(action: session.dismissFailure) {
                Image(systemName: "xmark")
            }
            .opacity(0.64)
            .accessibilityLabel("Dismiss suggestion")
            .help("Dismiss suggestion (\(shortcuts.label(.dismissFailure)))")
        }
        .buttonStyle(TerminalActionStyle(quiet: true))
        .padding(.horizontal, 18)
        .frame(height: max(34, session.terminalAppearance.fontSize + 17))
        .background(session.terminalAppearance.background)
    }


}

struct TerminalShortcutHint: View {
    let keys: String

    var body: some View {
        Text(keys)
            .font(.caption2.monospaced().weight(.medium))
            .foregroundStyle(.foreground.opacity(0.74))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct TerminalTabSelectedKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var terminalTabSelected: Bool {
        get { self[TerminalTabSelectedKey.self] }
        set { self[TerminalTabSelectedKey.self] = newValue }
    }
}

struct TerminalHostView: NSViewRepresentable {
    @Environment(WindowSession.self) private var session
    @Environment(\.terminalTabSelected) private var terminalTabSelected
    @Environment(\.quickTerminalTab) private var quickTerminalTab

    final class Coordinator {
        weak var session: WindowSession?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    #if !VULTO_SKIP_GHOSTTY
    @Environment(\.openWindow) private var openWindow
    @Environment(\.isQuickTerminal) private var isQuickTerminal

    func makeNSView(context: Context) -> GhosttyTerminalSurface {
        let view = GhosttyTerminalSurface(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.initialDirectory = session.initialDirectory
        view.initialCommand = session.terminalConversation.flatMap(AgentSession.nativeResumeCommand(for:))
        if let initialDirectory = session.initialDirectory { view.workingDirectory = initialDirectory }
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalSurface, context: Context) {
        session.attachTerminal(nsView)
        context.coordinator.session = session
        session.revealQuickTab = quickTerminalTab?.reveal
        nsView.focusOnAttach = terminalTabSelected
        nsView.activityPane = session.id
        nsView.onPaneClosed = { [weak session, weak nsView] in
            if let nsView { session?.detachTerminal(nsView) }
        }
        let action = openWindow
        let openTerminal = isQuickTerminal ? (QuickTerminalController.shared.openTerminal ?? {}) : { action(id: "terminal") }
        nsView.openWindow = openTerminal
        let current = session
        nsView.onFocus = { [weak current] in current?.didFocus() }
        nsView.onSplit = { [weak current] direction in current?.split?(direction) }
        nsView.onClosePane = { [weak current] in current?.closePane?() == true }
        nsView.onCloseTab = quickTerminalTab?.close ?? { [weak current] in current?.closeWorkspaceTab() == true }
        nsView.onTerminalActions = { [weak current] selection, point in
            guard let current else { return }
            let redactor = current.blocks.includingShellSecrets(current.agent.promptRedactor())
            current.presentDialog(.terminalActions(selection.map { String(redactor.redact($0).prefix(24_000)) }, at: point))
        }
        session.newWindow = openTerminal
        nsView.openTab = { [weak current] in current?.newTab?() }
        nsView.onWindowAttached = { [weak nsView] window in
            window.tabbingMode = .disallowed
            DispatchQueue.main.async { [weak nsView] in
                if let nsView { nsView.onAppearance?(nsView.terminalAppearance) }
            }
        }
        nsView.onPrompt = { [weak current] in current?.recordDirectory($0) }
        nsView.onScreenAtPrompt = { [weak current] in current?.blocks.promptAppeared(screen: $0) }
        nsView.onCommandStart = { [weak current] command, cwd in
            guard let current else { return }
            current.blocks.started(command, cwd: cwd, redactor: current.agent.promptRedactor())
        }
        nsView.onCommandFinish = { [weak current] status, screen in
            current?.blocks.completed(status: status, screen: screen)
        }
        nsView.onConfirmation = { [weak current] title, completion in
            guard let current else { completion(false); return }
            current.presentDialog(.confirm(title, completion))
        }
        let quickTerminal = isQuickTerminal
        nsView.onAppearance = { [weak current, weak nsView] appearance in
            current?.terminalAppearance = appearance
            if !quickTerminal, let window = nsView?.window {
                window.titlebarAppearsTransparent = appearance.theme != nil
                window.backgroundColor = appearance.theme == nil ? .windowBackgroundColor : NSColor(appearance.control)
            }
        }
        nsView.lastCommand = { [weak current] cwd in
            current?.blocks.blocks.first(where: { $0.cwd == cwd })
        }
        current.blocks.onCompleted = { [weak nsView] block, redactor in
            nsView?.observeCompletion(block, redactor: redactor)
        }
        let appearance = nsView.terminalAppearance
        if current.terminalAppearance != appearance {
            DispatchQueue.main.async { [weak current, weak nsView] in
                if let nsView, current != nil { nsView.onAppearance?(nsView.terminalAppearance) }
            }
        }
        nsView.modelCompletion = { [weak current] prefix, cwd in
            guard let current else { return nil }
            return await current.agent.suggestCommand(prefix: prefix, cwd: cwd, capture: current.blocks)
        }
    }


    static func dismantleNSView(_ nsView: GhosttyTerminalSurface, coordinator: Coordinator) {
        coordinator.session?.detachTerminal(nsView)
        nsView.destroySurface()
    }
    #else
    func makeNSView(context: Context) -> PlaceholderTerminalSurface {
        let view = PlaceholderTerminalSurface(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: PlaceholderTerminalSurface, context: Context) {
        session.attachTerminal(nsView)
        context.coordinator.session = session
        session.revealQuickTab = quickTerminalTab?.reveal
    }

    static func dismantleNSView(_ nsView: PlaceholderTerminalSurface, coordinator: Coordinator) {
        coordinator.session?.detachTerminal(nsView)
    }
    #endif
}

import AppKit
import VultoAgent
import SwiftUI

struct AgentPanelView: View {
    var isDetached = false
    @Environment(WindowSession.self) private var session
    @State private var shortcuts = ShortcutSettings.shared
    @FocusState private var inputFocused: Bool
    @FocusState private var approvalFocused: Bool
    @State private var insertError: String?
    @State private var followsLatest = true
    @State private var transcriptFrame: CGRect?
    @State private var transcriptHeight: CGFloat = 0

    private var agent: AgentSession { session.agent }
    private var foreground: Color { session.terminalAppearance.foreground }
    private var appearance: TerminalAppearance { session.terminalAppearance }
    private var secondary: Color { appearance.muted }
    private var background: Color { session.terminalAppearance.background }
    private var canSend: Bool {
        agent.maySend && !session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if !agent.turns.isEmpty || !agent.permissions.isEmpty { transcript }
            else { Spacer(minLength: 0) }
            connectionStatus
            if let error = agent.modelError { Text(error).foregroundStyle(secondary) }
            if let insertError { Text(insertError).font(.caption).foregroundStyle(secondary) }
            composer
                .layoutPriority(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(appearance.panel)
        .buttonStyle(TerminalActionStyle())
        .task {
            agent.refreshSettings()
            agent.connectToTerminal(cwd: session.workingDirectory)
            if session.approvalFocus == 0 { inputFocused = true }
        }
        .onChange(of: inputFocused) { _, focused in
            if focused && !isDetached { session.didFocus() }
        }
        .onChange(of: session.agentFocus) { _, _ in
            agent.connectToTerminal(cwd: session.workingDirectory)
            if session.approvalFocus == 0 { inputFocused = true }
        }
        .onChange(of: session.workingDirectory) { _, directory in
            agent.connectToTerminal(cwd: directory)
        }
        .onChange(of: agent.activeTurn) { previous, current in
            if previous != nil, current == nil { agent.connectToTerminal(cwd: session.workingDirectory) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vultoSettingsChanged)) { _ in agent.refreshSettings() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .foregroundStyle(appearance.accent)
                .accessibilityHidden(true)
            Text("AI Chat")
                .fontWeight(.semibold)
                .foregroundStyle(appearance.accent)
                .accessibilityAddTraits(.isHeader)
            if !isDetached {
                OpenChatWindowButton()
                    .buttonStyle(TerminalActionStyle(quiet: true))
            }
            Spacer()
            yoloControl
            ModelPickerView(agent: agent)
                .buttonStyle(TerminalActionStyle(quiet: true))
                .foregroundStyle(secondary)
            if !isDetached {
                Button(VultoShortcut.closeChat.title, systemImage: "minus") {
                    VultoShortcut.closeChat.perform(in: session)
                }
                .labelStyle(.iconOnly)
                .layoutPriority(1)
                .buttonStyle(TerminalActionStyle(quiet: true))
                .help("\(VultoShortcut.closeChat.title) (\(shortcuts.label(.closeChat)))")
            }
        }
        .font(appearance.font(at: 11))
    }

    private var yoloControl: some View {
        let help = agent.canUseYOLO
            ? "Automatically approve tool requests, including file edits and shell commands, in this chat."
            : "YOLO is available when a tool-capable local agent is connected."
        let icon = agent.yoloEnabled ? "bolt.fill" : "bolt"
        return Button { agent.toggleYOLO() } label: {
            ViewThatFits(in: .horizontal) {
                Label(agent.yoloEnabled ? "YOLO on" : "YOLO", systemImage: icon).fixedSize()
                Image(systemName: icon).fixedSize()
            }
            .foregroundStyle(agent.yoloEnabled ? appearance.accent : secondary)
        }
        .buttonStyle(TerminalActionStyle(quiet: !agent.yoloEnabled))
        .disabled(!agent.canUseYOLO)
        .vultoShortcut(.yolo)
        .help(help)
        .accessibilityLabel("YOLO mode")
        .accessibilityValue(agent.yoloEnabled ? "On" : "Off")
        .accessibilityHint(help)
    }

    @ViewBuilder
    private var connectionStatus: some View {
        if !agent.isHTTP {
            switch agent.connection {
            case .idle, .starting:
                TerminalProgress(label: "Connecting to \(agent.agentName)…").foregroundStyle(secondary)
            case .failed(let message):
                HStack(alignment: .firstTextBaseline) {
                    Text(message).lineLimit(3).foregroundStyle(secondary).textSelection(.enabled)
                    Button("Retry") { agent.restart(cwd: session.workingDirectory) }
                        .vultoShortcut(.retryChat).underline()
                }
            case .ready:
                EmptyView()
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(agent.turns) { turn in
                        turnView(turn)
                    }
                    if let request = agent.permissions.first { permissionBlock(request) }
                    Color.clear.frame(height: 1).id("transcript-end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .named("agent-transcript"))
                } action: { frame in
                    let previous = transcriptFrame
                    transcriptFrame = frame
                    // Layout can grow during a stream. An upward scroll moves the content toward the viewport.
                    if transcriptHeight > 0, frame.maxY <= transcriptHeight + 16 {
                        followsLatest = true
                    } else if let previous, frame.minY > previous.minY + 1, frame.height == previous.height {
                        followsLatest = false
                    }
                }
            }
            .coordinateSpace(name: "agent-transcript")
            .defaultScrollAnchor(.bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                transcriptHeight = height
                if let transcriptFrame, transcriptFrame.maxY <= height + 16 {
                    followsLatest = true
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest {
                    Button(agent.permissions.isEmpty ? "Jump to latest" : "Review approval", systemImage: "arrow.down") {
                        followsLatest = true
                        proxy.scrollTo("transcript-end", anchor: .bottom)
                    }
                    .vultoShortcut(.reviewChat)
                    .buttonStyle(TerminalActionStyle(filled: true, fillColor: background))
                    .padding(4)
                }
            }
            .onChange(of: session.approvalFocus, initial: true) { _, request in
                if request > 0 { revealApproval(using: proxy) }
            }
            .onChange(of: agent.activeTurn) { _, _ in
                if followsLatest { proxy.scrollTo("transcript-end", anchor: .bottom) }
            }
            .onChange(of: transcriptFrame?.height) { _, _ in
                if followsLatest { proxy.scrollTo("transcript-end", anchor: .bottom) }
            }
        }
    }

    private func revealApproval(using proxy: ScrollViewProxy) {
        guard !agent.permissions.isEmpty else {
            session.approvalFocus = 0
            return
        }
        followsLatest = true
        proxy.scrollTo("transcript-end", anchor: .bottom)
        Task { @MainActor in
            guard session.approvalFocus > 0 else { return }
            session.approvalFocus = 0
            if !agent.permissions.isEmpty { approvalFocused = true }
        }
    }

    private func turnView(_ turn: AgentSession.Turn) -> some View {
        let streaming = turn.id == agent.activeTurn
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("You").font(.caption.weight(.semibold)).foregroundStyle(secondary)
                Text(turn.prompt).textSelection(.enabled)
                if turn.attachmentCount > 0 {
                    Label("Attached output (\(turn.attachmentCount))", systemImage: "paperclip")
                        .font(.caption)
                        .foregroundStyle(secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 6) {
                Text("AI").font(.caption.weight(.semibold)).foregroundStyle(appearance.accent)
                turnActivity(turn)
                if !turn.reply.isEmpty {
                    SelectableAgentReply(text: turn.reply, appearance: session.terminalAppearance) { selection in
                        let safe = agent.promptRedactor().redact(selection)
                        session.presentDialog(.selection(String(safe.prefix(24_000)), title: "Agent reply selection"))
                    }
                }
                if !streaming, !turn.reply.isEmpty {
                    ForEach(ReplyCommands.extract(from: turn.reply), id: \.self) { command in
                        HStack(spacing: 8) {
                            Text(command).textSelection(.enabled).lineLimit(2)
                            Spacer(minLength: 0)
                            Button("Insert in Terminal", systemImage: "terminal") { insert(command) }
                        }
                    }
                }
                if streaming, agent.permissions.isEmpty {
                    TerminalProgress(label: progressLabel(for: turn))
                        .font(.caption)
                        .foregroundStyle(secondary)
                }
                if let status = turn.status { Text(status).font(.caption).foregroundStyle(secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private func turnActivity(_ turn: AgentSession.Turn) -> some View {
        if !turn.thoughts.isEmpty || !turn.plan.isEmpty || !turn.tools.isEmpty {
            DisclosureGroup("Activity") {
                VStack(alignment: .leading, spacing: 5) {
                    if !turn.thoughts.isEmpty { Text(turn.thoughts).textSelection(.enabled) }
                    ForEach(turn.plan.indices, id: \.self) { index in
                        let entry = turn.plan[index]
                        Label(entry.content, systemImage: entry.status == "completed" ? "checkmark.circle" : "circle")
                    }
                    ForEach(turn.tools) { tool in
                        HStack(alignment: .firstTextBaseline) {
                            Text(tool.title)
                            Spacer(minLength: 4)
                            if let status = tool.status { Text(status.replacingOccurrences(of: "_", with: " ")) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .font(.caption)
            .foregroundStyle(secondary)
        }
    }

    private func progressLabel(for turn: AgentSession.Turn) -> String {
        if agent.stopping { return "Stopping…" }
        if turn.tools.contains(where: { ["pending", "in_progress", "running"].contains($0.status ?? "") }) {
            return "Using tools…"
        }
        return turn.reply.isEmpty ? "Thinking…" : "Writing…"
    }

    private func permissionBlock(_ request: ACPPermissionRequest) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Permission requested").fontWeight(.semibold)
            Text(agent.permissionTitle(request)).textSelection(.enabled)
            if let command = agent.permissionCommand(request) {
                ScrollView {
                    Text(command).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 70)
            }
            HStack(spacing: 18) {
                Button("Deny") { agent.deny(request) }
                    .focused($approvalFocused)
                    .help("Deny (\(shortcuts.label(.deny)))")
                Button("Approve once") { agent.approve(request) }
                    .help("Approve once (\(shortcuts.label(.approve)))")
                    .disabled(AgentSession.approvalOption(for: request) == nil)
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(foreground.opacity(0.55)).frame(width: 2) }
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(agent.attachments) { attachment in
                    Button {
                        agent.removeAttachment(attachment.id)
                    } label: {
                        HStack(spacing: 5) {
                            Label(attachment.title, systemImage: "paperclip").lineLimit(1)
                            Image(systemName: "xmark").imageScale(.small).accessibilityHidden(true)
                        }
                    }
                    .help("Remove attachment")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(secondary)
    }

    private var composer: some View {
        @Bindable var session = session
        let shape = RoundedRectangle(cornerRadius: 5)
        return VStack(alignment: .leading, spacing: 5) {
            if !agent.attachments.isEmpty { attachments }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about your terminal", text: $session.agentDraft,
                          prompt: Text("Ask about your terminal").foregroundColor(secondary), axis: .vertical)
                    .textFieldStyle(.plain)
                    .foregroundStyle(foreground)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                if let preset = agent.selectedPreset {
                    Button(agent.missingKey ? "Add \(preset.displayName) key" : "API key") { session.presentDialog(.providerKey(preset)) }
                        .vultoShortcut(.providerKey)
                        .lineLimit(1)
                        .disabled(agent.activeTurn != nil)
                }
                sendControl
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(appearance.background, in: shape)
            .overlay { shape.strokeBorder(inputFocused ? appearance.accent.opacity(0.6) : appearance.rule).allowsHitTesting(false) }

            Label(agent.isHTTP || agent.connectedAgent?.id == "claude-print"
                  ? "Terminal context included · Chat only"
                  : "Terminal context included", systemImage: "terminal")
                .font(appearance.font(at: 10))
                .foregroundStyle(secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var sendControl: some View {
        if agent.activeTurn != nil {
            Button { agent.stop() } label: {
                Label(agent.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill")
            }
            .fixedSize()
            .vultoShortcut(.stop)
            .disabled(agent.stopping)
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .fontWeight(.semibold)
                    .foregroundStyle(canSend ? background : foreground)
                    .accessibilityLabel("Send")
            }
            .buttonStyle(TerminalActionStyle(filled: canSend, fillColor: appearance.accent))
            .fixedSize()
            .help("Send (\(shortcuts.label(.send)))")
            .vultoShortcut(.send)
            .disabled(!canSend)
        }
    }

    private func insert(_ command: String) {
        guard let terminal = session.terminal, terminal.isAtPrompt else {
            insertError = "Wait for the shell prompt before inserting."
            return
        }
        insertError = nil
        if terminal.isInputEmpty {
            insertAtPrompt(command)
        } else {
            session.presentDialog(.confirm("Replace the current command line?") { approved in
                if approved { insertAtPrompt(command) }
            })
        }
    }

    private func insertAtPrompt(_ command: String) {
        guard session.terminal?.insertCommand(command) == true else {
            insertError = "The shell prompt changed or is unavailable. Try again at the prompt."
            return
        }
        session.focusChatTerminal()
    }

    private func send() {
        guard canSend else { return }
        let directory = session.workingDirectory
        if !agent.isHTTP, agent.directory != directory {
            agent.connectToTerminal(cwd: directory)
            return
        }
        guard agent.send(session.agentDraft, terminalContext: (directory, session.blocks)) != nil else { return }
        followsLatest = true
        session.agentDraft = ""
        inputFocused = true
    }
}

final class DedicatedChatWindow: NSWindow {
    var onClose: (() -> Void)?

    init(session: WindowSession) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        title = "AI Chat"
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        if session.activityWindow === QuickTerminalController.shared.window { level = .floating }
        contentMinSize = CGSize(width: 360, height: 280)
        contentViewController = NSHostingController(rootView: MainWindowView(chatOnly: true).environment(session))
        if let frame = session.activityWindow?.screen?.visibleFrame {
            let size = self.frame.size
            setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        } else {
            center()
        }
    }

    override func close() {
        super.close()
        onClose?()
        onClose = nil
    }
}

private struct OpenChatWindowButton: View {
    @Environment(WindowSession.self) private var session
    @State private var shortcuts = ShortcutSettings.shared

    var body: some View {
        Button {
            VultoShortcut.chatWindow.perform(in: session)
        } label: {
            ViewThatFits(in: .horizontal) {
                Text("\(Image(systemName: "arrow.up.right.square")) Open in a New Window").fixedSize()
                Text(Image(systemName: "arrow.up.right.square")).fixedSize()
            }
        }
        .vultoShortcut(.chatWindow)
        .accessibilityLabel("Open AI Chat in a New Window")
        .help("Open AI Chat in a New Window (\(shortcuts.label(.chatWindow)))")
    }
}

private struct SelectableAgentReply: NSViewRepresentable {
    let text: String
    let appearance: TerminalAppearance
    let attach: (String) -> Void

    func makeNSView(context: Context) -> ReplyView {
        let view = ReplyView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        return view
    }

    func updateNSView(_ view: ReplyView, context: Context) {
        if view.renderedSource != text || view.renderedAppearance != appearance {
            let range = view.selectedRange()
            view.textStorage?.setAttributedString(AgentReplyMarkdown.render(text, appearance: appearance))
            view.renderedSource = text
            view.renderedAppearance = appearance
            if NSMaxRange(range) <= view.string.utf16.count { view.setSelectedRange(range) }
        }
        view.linkTextAttributes = [.foregroundColor: NSColor(appearance.accent), .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.attach = attach
        view.toolTip = "Attach selected text (\(ShortcutSettings.shared.label(.attachReplySelection)))"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ReplyView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let container = view.textContainer,
              let layout = view.layoutManager
        else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    @MainActor
    final class ReplyView: NSTextView {
        var attach: ((String) -> Void)?
        var renderedSource: String?
        var renderedAppearance: TerminalAppearance?

        override func rightMouseDown(with event: NSEvent) {
            _ = attachSelection()
        }

        override func keyDown(with event: NSEvent) {
            if ShortcutSettings.shared.matches(.attachReplySelection, event), !event.isARepeat, attachSelection() { return }
            super.keyDown(with: event)
        }

        private func attachSelection() -> Bool {
            guard let attach, let range = Range(selectedRange(), in: string), !range.isEmpty else { return false }
            attach(String(string[range]))
            return true
        }
    }
}

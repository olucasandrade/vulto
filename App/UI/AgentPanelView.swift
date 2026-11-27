import AppKit
import VultoAgent
import SwiftUI

struct AgentPanelView: View {
    @Environment(WindowSession.self) private var session
    @FocusState private var inputFocused: Bool
    @State private var insertError: String?

    private var agent: AgentSession { session.agent }
    private var foreground: Color { session.terminalAppearance.foreground }
    private var secondary: Color { foreground.opacity(0.65) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !agent.turns.isEmpty || !agent.permissions.isEmpty { transcript }
            else { Spacer(minLength: 0) }
            connectionStatus
            if let error = agent.modelError { Text(error).foregroundStyle(secondary) }
            if !agent.attachments.isEmpty { attachments }
            if let insertError { Text(insertError).font(.caption).foregroundStyle(secondary) }
            composer
            controls
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(foreground.opacity(0.07))
        .buttonStyle(TerminalActionStyle())
        .task {
            agent.refreshSettings()
            agent.connectToTerminal(cwd: session.workingDirectory)
            inputFocused = true
        }
        .onChange(of: session.agentFocus) { _, _ in
            agent.connectToTerminal(cwd: session.workingDirectory)
            inputFocused = true
        }
        .onChange(of: session.workingDirectory) { _, directory in
            agent.connectToTerminal(cwd: directory)
        }
        .onChange(of: agent.activeTurn) { previous, current in
            if previous != nil, current == nil { agent.connectToTerminal(cwd: session.workingDirectory) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vultoSettingsChanged)) { _ in agent.refreshSettings() }
        .onExitCommand {
            if session.modelPickerVisible { session.modelPickerVisible = false }
            else { session.togglePanel() }
        }

    }

    private var header: some View {
        HStack(spacing: 8) {
            Label("AI Chat", systemImage: "sparkle")
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if agent.activeTurn != nil, agent.permissions.isEmpty {
                TerminalProgress(label: agent.stopping ? "Stopping…" : "Working…")
                    .foregroundStyle(secondary)
            }
        }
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
                    Button("Retry") { agent.restart(cwd: session.workingDirectory) }.underline()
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
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: agent.permissions.first?.id) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: agent.activeTurn) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: agent.turns.last?.reply) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
        }
    }

    private func turnView(_ turn: AgentSession.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("You").font(.caption.weight(.semibold)).foregroundStyle(secondary)
                Text(turn.prompt).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(foreground.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 6) {
                Text("AI").font(.caption.weight(.semibold)).foregroundStyle(secondary)
                if turn.attachmentCount > 0 {
                    Label("Attached output (\(turn.attachmentCount))", systemImage: "paperclip")
                        .foregroundStyle(secondary)
                }
                if !turn.thoughts.isEmpty {
                    DisclosureGroup("Reasoning") { Text(turn.thoughts).textSelection(.enabled) }
                        .foregroundStyle(secondary)
                }
                ForEach(turn.plan.indices, id: \.self) { index in
                    let entry = turn.plan[index]
                    Label(entry.content, systemImage: entry.status == "completed" ? "checkmark.circle" : "circle")
                        .foregroundStyle(secondary)
                }
                ForEach(turn.tools) { tool in
                    HStack(alignment: .firstTextBaseline) {
                        Text(tool.title)
                        Spacer(minLength: 4)
                        if let status = tool.status { Text(status.replacingOccurrences(of: "_", with: " ")) }
                    }
                    .foregroundStyle(secondary)
                }
                if !turn.reply.isEmpty {
                    SelectableAgentReply(text: turn.reply, appearance: session.terminalAppearance) { selection in
                        let safe = agent.promptRedactor().redact(selection)
                        session.presentDialog(.selection(String(safe.prefix(24_000)), title: "Agent reply selection"))
                    }
                }
                if !turn.reply.isEmpty {
                    ForEach(ReplyCommands.extract(from: turn.reply), id: \.self) { command in
                        HStack(spacing: 8) {
                            Text(command).textSelection(.enabled).lineLimit(2)
                            Spacer(minLength: 0)
                            Button("Insert in Terminal", systemImage: "terminal") { insert(command) }
                        }
                    }
                }
                if let status = turn.status { Text(status).foregroundStyle(secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
        }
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
                Button("Approve once") { agent.approve(request) }
                    .disabled(AgentSession.approvalOption(for: request) == nil)
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(foreground.opacity(0.55)).frame(width: 2) }
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(agent.attachments) { attachment in
                    Button {
                        agent.removeAttachment(attachment.id)
                    } label: {
                        Label(attachment.title, systemImage: "paperclip").lineLimit(1)
                    }
                    .help("Remove attachment")
                }
            }
        }
        .foregroundStyle(secondary)
    }

    private var composer: some View {
        @Bindable var session = session
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("›").foregroundStyle(secondary).accessibilityHidden(true)
            TextField("Ask about your terminal", text: $session.agentDraft, prompt: Text("Ask about your terminal").foregroundStyle(secondary), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(send)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(foreground.opacity(inputFocused ? 0.11 : 0.06), in: RoundedRectangle(cornerRadius: 5))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(agent.isHTTP || agent.connectedAgent?.id == "claude-print"
                ? "Terminal context included · Chat only"
                : "Terminal context included")
                .font(.caption)
            HStack(spacing: 16) {
                ModelPickerView(agent: agent)
                if let preset = agent.selectedPreset {
                    Button(agent.missingKey ? "Add \(preset.displayName) key" : "API key") { session.presentDialog(.providerKey(preset)) }
                        .disabled(agent.activeTurn != nil)
                }
                Spacer(minLength: 0)
                if agent.activeTurn != nil {
                    Button(agent.stopping ? "Stopping…" : "Stop") { agent.stop() }
                        .disabled(agent.stopping)
                } else {
                    Button("Send  ⌘↩", action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!agent.maySend || session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .foregroundStyle(secondary)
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
        session.terminal?.focus()
    }

    private func send() {
        guard agent.maySend, !session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let directory = session.workingDirectory
        if !agent.isHTTP, agent.directory != directory {
            agent.connectToTerminal(cwd: directory)
            return
        }
        guard agent.send(session.agentDraft, terminalContext: (directory, session.blocks)) != nil else { return }
        session.agentDraft = ""
        inputFocused = true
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
        view.linkTextAttributes = [.foregroundColor: NSColor(appearance.foreground), .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.attach = attach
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
            guard let range = Range(selectedRange(), in: string), !range.isEmpty else { return }
            attach?(String(string[range]))
        }

    }
}

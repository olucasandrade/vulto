import AppKit
import RaioAgent
import SwiftUI

struct AgentPanelView: View {
    @Environment(WindowSession.self) private var session
    @FocusState private var inputFocused: Bool
    @State private var editingKey: HTTPProviderPreset?

    private var agent: AgentSession { session.agent }
    private var foreground: Color { session.terminalAppearance.foreground }
    private var secondary: Color { foreground.opacity(0.65) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !agent.turns.isEmpty { transcript }
            if let request = agent.permissions.first { permissionBlock(request) }
            connectionStatus
            if let error = agent.modelError { Text(error).foregroundStyle(secondary) }
            if !agent.attachments.isEmpty { attachments }
            composer
            controls
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            Rectangle().fill(foreground.opacity(0.23)).frame(height: 1)
        }
        .buttonStyle(.plain)
        .task {
            agent.refreshSettings()
            agent.connectToTerminal(cwd: session.workingDirectory)
            inputFocused = true
        }
        .onChange(of: session.agentFocus) { _, _ in
            agent.connectToTerminal(cwd: session.workingDirectory)
            inputFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .raioSettingsChanged)) { _ in agent.refreshSettings() }
        .onExitCommand { session.togglePanel() }
        .sheet(item: $editingKey) { preset in
            ProviderKeyView(preset: preset, agent: agent)
                .font(.body)
                .foregroundStyle(.primary)
                .tint(.accentColor)
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        if !agent.isHTTP {
            switch agent.connection {
            case .idle, .starting:
                Text("Connecting to \(agent.agentName)…").foregroundStyle(secondary)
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
                    Color.clear.frame(height: 1).id("transcript-end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 230)
            .defaultScrollAnchor(.bottom)
            .onChange(of: agent.activeTurn) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: agent.turns.last?.reply) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
        }
    }

    private func turnView(_ turn: AgentSession.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("›").foregroundStyle(secondary).accessibilityHidden(true)
                Text(turn.prompt).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 6) {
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
                        agent.attachSelection(selection, title: "Agent reply selection")
                    }
                }
                if let status = turn.status { Text(status).foregroundStyle(secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle().fill(foreground.opacity(0.23)).frame(width: 1)
            }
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
            .buttonStyle(.bordered)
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
    }

    private var controls: some View {
        HStack(spacing: 16) {
            ModelPickerView(agent: agent)
            if let preset = agent.selectedPreset {
                Button(agent.missingKey ? "Add \(preset.displayName) key" : "API key") { editingKey = preset }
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
        .foregroundStyle(secondary)
    }

    private func send() {
        guard agent.maySend, !session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard agent.send(session.agentDraft) != nil else { return }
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
        if view.string != text {
            let range = view.selectedRange()
            view.string = text
            if NSMaxRange(range) <= text.utf16.count { view.setSelectedRange(range) }
        }
        view.font = appearance.fontName.flatMap { NSFont(name: $0, size: appearance.fontSize) }
            ?? NSFont.monospacedSystemFont(ofSize: appearance.fontSize, weight: .regular)
        view.textColor = NSColor(appearance.foreground)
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

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            if selectedRange().length > 0 {
                let item = NSMenuItem(title: "Attach to Agent", action: #selector(attachReplySelection), keyEquivalent: "")
                item.target = self
                menu.insertItem(item, at: 0)
            }
            return menu
        }

        @objc private func attachReplySelection() {
            guard let range = Range(selectedRange(), in: string), !range.isEmpty else { return }
            attach?(String(string[range]))
        }
    }
}

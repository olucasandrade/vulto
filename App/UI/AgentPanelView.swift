import RaioAgent
import SwiftUI

struct AgentPanelView: View {
    @Environment(WindowSession.self) private var session
    @FocusState private var inputFocused: Bool
    @State private var editingKey: HTTPProviderPreset?

    private var agent: AgentSession { session.agent }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            if let request = agent.permissions.first {
                Divider()
                permissionCard(request)
            }
            Divider()
            if let modelError = agent.modelError {
                Text(modelError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            }
            if agent.missingKey, let preset = agent.selectedPreset {
                Button("Add \(preset.displayName) Key") { editingKey = preset }
                    .padding(.top, 10)
            }
            if !agent.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(agent.attachments) { attachment in
                            Button {
                                agent.removeAttachment(attachment.id)
                            } label: {
                                Label(attachment.title, systemImage: "xmark.circle")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .help("Remove attached output")
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.top, 9)
            }
            composer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            agent.connect(cwd: session.workingDirectory)
            inputFocused = true
        }
        .onDisappear { agent.disconnect() }
        .sheet(item: $editingKey) { preset in
            ProviderKeyView(preset: preset, agent: agent)
        }
    }

    private var header: some View {
        HStack {
            Text("Agent").font(.headline)
            Spacer(minLength: 6)
            ModelPickerView(agent: agent)
            if let preset = agent.selectedPreset, !agent.missingKey {
                Button {
                    editingKey = preset
                } label: {
                    Image(systemName: "key")
                }
                .buttonStyle(.borderless)
                .help("Update API Key")
                .accessibilityLabel("Update API Key")
                .disabled(agent.activeTurn != nil)
            }
            Button {
                session.togglePanel()
            } label: {
                Image(systemName: "sidebar.trailing")
            }
            .buttonStyle(.borderless)
            .help("Hide Agent Panel (⌘L)")
            .accessibilityLabel("Hide Agent Panel")
        }
        .padding(14)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(agent.turns) { turn in
                        turnView(turn)
                    }
                    if agent.isHTTP {
                        if agent.turns.isEmpty {
                            Text("Send a one-shot message to this model.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        switch agent.connection {
                        case .idle, .starting:
                            ProgressView("Starting OpenCode…")
                                .controlSize(.small)
                        case .ready where agent.turns.isEmpty:
                            Text("Ask OpenCode about this directory.")
                                .foregroundStyle(.secondary)
                        case .failed(let message):
                            VStack(alignment: .leading, spacing: 8) {
                                Text(message).textSelection(.enabled)
                                Button("Restart") { agent.restart(cwd: session.workingDirectory) }
                            }
                        case .ready:
                            EmptyView()
                        }
                    }
                    Color.clear.frame(height: 1).id("transcript-end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .onChange(of: agent.activeTurn) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: agent.turns.last?.reply) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
        }
    }

    private func turnView(_ turn: AgentSession.Turn) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(turn.prompt)
                .textSelection(.enabled)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            if turn.attachmentCount > 0 {
                Label("Attached output (\(turn.attachmentCount))", systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !turn.thoughts.isEmpty {
                DisclosureGroup("Reasoning") {
                    Text(turn.thoughts)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .font(.caption)
            }
            if !turn.plan.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Plan").font(.caption.weight(.semibold))
                    ForEach(turn.plan.indices, id: \.self) { index in
                        let entry = turn.plan[index]
                        Label(entry.content, systemImage: entry.status == "completed" ? "checkmark.circle" : "circle")
                            .font(.callout)
                    }
                }
            }
            ForEach(turn.tools) { tool in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "wrench")
                    Text(tool.title)
                    Spacer(minLength: 4)
                    if let status = tool.status { Text(status.replacingOccurrences(of: "_", with: " ")) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            if !turn.reply.isEmpty { Text(turn.reply).textSelection(.enabled) }
            if let status = turn.status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func permissionCard(_ request: ACPPermissionRequest) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Permission requested").font(.callout.weight(.semibold))
            Text(agent.permissionTitle(request)).font(.callout).textSelection(.enabled)
            if let command = agent.permissionCommand(request) {
                ScrollView {
                    Text(command)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 86)
            }
            HStack {
                Button("Deny") { agent.deny(request) }
                Button("Approve") { agent.approve(request) }
                    .disabled(AgentSession.approvalOption(for: request) == nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private var composer: some View {
        @Bindable var session = session
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(agent.isHTTP ? "Message Model" : "Message OpenCode", text: $session.agentDraft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit(send)
            if agent.activeTurn != nil {
                Button(agent.stopping ? "Stopping…" : "Stop") { agent.stop() }
                    .disabled(agent.stopping)
            } else {
                Button("Send", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!agent.maySend || session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
    }

    private func send() {
        guard agent.maySend, !session.agentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        agent.send(session.agentDraft)
        session.agentDraft = ""
        inputFocused = true
    }
}

struct InlineAskView: View {
    @Environment(WindowSession.self) private var session
    @FocusState private var inputFocused: Bool
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask").font(.headline)
            TextField("Ask about the terminal", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($inputFocused)
                .onSubmit(continueInAgent)
            HStack {
                Spacer()
                Button("Cancel") { session.inlineAskVisible = false }
                    .keyboardShortcut(.cancelAction)
                Button("Continue in Agent", action: continueInAgent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { inputFocused = true }
    }

    private func continueInAgent() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        session.agentDraft = draft
        session.inlineAskVisible = false
        if !session.panelVisible { session.togglePanel() }
    }
}

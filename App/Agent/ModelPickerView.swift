import RaioAgent
import SwiftUI

struct ModelButtonAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ModelPickerView: View {
    @Environment(WindowSession.self) private var session
    let agent: AgentSession

    var body: some View {
        Button {
            session.modelPickerVisible.toggle()
        } label: {
            HStack(spacing: 7) {
                Text(agent.selectedModel?.displayName ?? "Choose model").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
        }
        .anchorPreference(key: ModelButtonAnchor.self, value: .bounds) { $0 }
        .disabled(agent.activeTurn != nil || agent.changingModel)
        .help("Switch model or agent")
    }
}

struct ModelDropdown: View {
    @Environment(WindowSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @FocusState private var focused: Bool
    let anchor: Anchor<CGRect>

    private var agent: AgentSession { session.agent }
    private var foreground: Color { session.terminalAppearance.foreground }
    private var muted: Color { foreground.opacity(0.65) }

    private var matches: [ModelDescriptor] {
        agent.availableModels.filter { query.isEmpty || name($0).localizedStandardContains(query) }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    var body: some View {
        GeometryReader { geometry in
            let button = geometry[anchor]
            let width = max(0, min(380, geometry.size.width - 20))
            let height = max(0, min(280, button.minY - 16))
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
                content
                    .frame(width: width, height: height, alignment: .topLeading)
                    .background(session.terminalAppearance.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(foreground.opacity(0.22)) }
                    .shadow(color: .black.opacity(0.42), radius: 14, y: 5)
                    .offset(x: max(10, min(button.minX, geometry.size.width - width - 10)),
                            y: max(6, button.minY - height - 6))
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .bottomLeading)))
        .task {
            focused = true
            await AgentSession.refreshInventory(onlyUndiscovered: true)
        }
        .onExitCommand(perform: close)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField("Filter models", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let match = matches.first { pick(match) }
                    }
            }
            .padding(8)
            .background(foreground.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(matches) { model in
                        Button { pick(model) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: model.id == agent.selectedModelID ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(muted)
                                Text(name(model)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .contentShape(Rectangle())
                            .background(foreground.opacity(model.id == agent.selectedModelID ? 0.12 : 0.04),
                                        in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                    }
                    if AgentSession.inventory.loading {
                        TerminalProgress(label: "Discovering models…").foregroundStyle(muted)
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? "No models available. Check AI Connections in Settings." : "No matching models")
                            .foregroundStyle(muted)
                    }
                }
            }
        }
        .font(session.terminalAppearance.font)
        .foregroundStyle(foreground)
        .padding(9)
    }

    private func name(_ model: ModelDescriptor) -> String {
        let provider = model.presetID.flatMap(HTTPPresets.named)?.displayName
            ?? agent.availableAgents.first(where: { $0.id == model.agentID })?.name
        return provider.map { "\($0) · \(model.displayName)" } ?? model.displayName
    }

    private func pick(_ model: ModelDescriptor) {
        agent.selectModel(model, cwd: session.workingDirectory)
        close()
    }

    private func close() {
        session.modelPickerVisible = false
        session.agentFocus += 1
    }
}

struct ProviderKeyView: View {
    let preset: HTTPProviderPreset
    let agent: AgentSession
    let close: () -> Void
    @FocusState private var inputFocused: Bool
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SecureField("API key", text: $draft)
                .focused($inputFocused)
                .padding(8)
                .background(.foreground.opacity(0.08))
                .onSubmit(save)
                .task { inputFocused = true }
            Text("Raio stores this key in your Mac’s Keychain.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("Save Key", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try agent.saveKey(draft, for: preset.keychainAccount)
            draft = ""
            close()
        } catch {
            self.error = "Could not save the key in Keychain."
        }
    }
}

struct CustomEndpointView: View {
    let agent: AgentSession
    let close: () -> Void
    @FocusState private var inputFocused: Bool
    @State private var base = ""
    @State private var model = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Base URL", text: $base, prompt: Text("https://example.com/v1"))
                .focused($inputFocused)
                .padding(8)
                .background(.foreground.opacity(0.08))
            TextField("Model ID", text: $model)
                .padding(8)
                .background(.foreground.opacity(0.08))
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("Save Endpoint") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(base.isEmpty || model.isEmpty)
            }
        }

        .onAppear {
            base = agent.customBaseURL?.absoluteString ?? ""
            model = agent.customModelID ?? ""
            inputFocused = true
        }
    }

    private func save() {
        do {
            try agent.configureCustom(base: base, model: model)
            close()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

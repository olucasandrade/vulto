import RaioAgent
import SwiftUI

struct ModelPickerView: View {
    @Environment(WindowSession.self) private var session
    let agent: AgentSession
    var body: some View {
        Button {
            session.presentDialog(.models)
        } label: {
            HStack(spacing: 6) {
                Text(agent.selectedModel?.displayName ?? "Choose model").lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .disabled(agent.activeTurn != nil || agent.changingModel)
        .help("Switch model or agent")
    }
}

struct ModelChoicesView: View {
    @Environment(WindowSession.self) private var session
    let agent: AgentSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !agent.availableAgents.isEmpty {
                    Text("Local agents").fontWeight(.semibold)
                    ForEach(agent.availableAgents) { configuration in
                        Button {
                            agent.selectAgent(configuration.id, cwd: session.workingDirectory)
                            session.dismissDialog()
                        } label: {
                            Label(configuration.name, systemImage: agent.connectedAgent?.id == configuration.id && !agent.isHTTP
                                  ? "checkmark" : "terminal")
                        }
                    }
                }
                choices(.free, title: "Free models")
                choices(.key, title: "API providers")
                choices(.plan, title: agent.agentName)
                Button("Configure Custom Endpoint…") { session.presentDialog(.endpoint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 350)
    }

    @ViewBuilder
    private func choices(_ badge: ModelBadge, title: String) -> some View {
        let models = agent.registry.models.filter { $0.badge == badge }
        if !models.isEmpty {
            Text(title).fontWeight(.semibold)
            ForEach(models) { choice($0) }
        }
    }

    private func choice(_ model: ModelDescriptor) -> some View {
        Button {
            agent.selectModel(model)
            session.dismissDialog()
        } label: {
            let provider = model.presetID.flatMap(HTTPPresets.named)?.displayName
            let name = provider.map { "\($0) · \(model.displayName)" } ?? model.displayName
            if model.id == agent.selectedModelID {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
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

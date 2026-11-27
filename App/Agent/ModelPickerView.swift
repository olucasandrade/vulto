import RaioAgent
import SwiftUI

struct ModelPickerView: View {
    @Environment(WindowSession.self) private var session
    let agent: AgentSession
    @State private var editingCustom = false

    var body: some View {
        Menu {
            choices(.free, title: "Free")
            choices(.key, title: "Key")
            choices(.plan, title: agent.agentName)
            if !agent.availableAgents.isEmpty {
                Section("Agents") {
                    ForEach(agent.availableAgents) { configuration in
                        Button {
                            agent.selectAgent(configuration.id, cwd: session.workingDirectory)
                        } label: {
                            if agent.connectedAgent?.id == configuration.id, !agent.isHTTP {
                                Label(configuration.name, systemImage: "checkmark")
                            } else {
                                Text(configuration.name)
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Configure Custom Endpoint…") { editingCustom = true }
        } label: {
            HStack(spacing: 6) {
                Text(agent.selectedModel?.displayName ?? "Choose model").lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(agent.activeTurn != nil || agent.changingModel)
        .help("Switch model or agent")
        .sheet(isPresented: $editingCustom) {
            CustomEndpointView(agent: agent)
                .font(.body)
                .foregroundStyle(.primary)
                .tint(.accentColor)
        }
    }

    @ViewBuilder
    private func choices(_ badge: ModelBadge, title: String) -> some View {
        let models = agent.registry.models.filter { $0.badge == badge }
        if !models.isEmpty {
            Section(title) {
                ForEach(models) { choice($0) }
            }
        }
    }

    private func choice(_ model: ModelDescriptor) -> some View {
        Button {
            agent.selectModel(model)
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
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(preset.displayName) API Key").font(.headline)
            SecureField("API key", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text("Raio stores this key in your Mac’s Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Key", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 360)
        .padding(20)
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try agent.saveKey(draft, for: preset.keychainAccount)
            draft = ""
            dismiss()
        } catch {
            self.error = "Could not save the key in Keychain."
        }
    }
}

private struct CustomEndpointView: View {
    let agent: AgentSession
    @Environment(\.dismiss) private var dismiss
    @State private var base = ""
    @State private var model = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Custom Endpoint").font(.headline)
            TextField("Base URL", text: $base, prompt: Text("https://example.com/v1"))
                .textFieldStyle(.roundedBorder)
            TextField("Model ID", text: $model)
                .textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Endpoint") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(base.isEmpty || model.isEmpty)
            }
        }
        .frame(width: 420)
        .padding(20)
        .onAppear {
            base = agent.customBaseURL?.absoluteString ?? ""
            model = agent.customModelID ?? ""
        }
    }

    private func save() {
        do {
            try agent.configureCustom(base: base, model: model)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

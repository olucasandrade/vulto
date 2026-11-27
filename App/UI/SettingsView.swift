import AppKit
import RaioAgent
import RaioCore
import SwiftUI

extension Notification.Name {
    static let raioUsageChanged = Notification.Name("sh.raio.app.usageChanged")
    static let raioSettingsChanged = Notification.Name("sh.raio.app.settingsChanged")
}

struct SettingsView: View {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let url = RaioPaths.settingsFile(home: home)

    @State private var settings = SettingsStore.load(from: Self.url)
    @State private var executable = ""
    @State private var appearance = ""
    @State private var appearingStatus: String?
    @State private var settingsAgent = AgentSession()
    @State private var editingProvider: HTTPProviderPreset?
    @State private var editingEndpoint = false
    @State private var status: String?
    @State private var editingAgent: AgentLaunchConfiguration?
    @State private var usage: [ModelUsage] = []
    @State private var usageUnavailable = false
    @State private var confirmingReset = false

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                generalTab.tabItem { Label("General", systemImage: "gearshape") }
                appearanceTab.tabItem { Label("Appearance", systemImage: "paintbrush") }
                connectionsTab.tabItem { Label("AI Connections", systemImage: "point.3.connected.trianglepath.dotted") }
                usageTab.tabItem { Label("Usage", systemImage: "chart.bar") }
            }
            HStack {
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Save Changes", action: save).keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 660, height: 570)
        .onAppear {
            settings = SettingsStore.load(from: Self.url)
            executable = settings.openCodeExecutable ?? ""
            settingsAgent.refreshSettings()
            #if !RAIO_SKIP_GHOSTTY
            appearance = (try? String(contentsOf: GhosttyRuntime.appearanceFile, encoding: .utf8)) ?? ""
            #endif
            refreshUsage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .raioUsageChanged)) { _ in refreshUsage() }
        .confirmationDialog("Clear local model usage history?", isPresented: $confirmingReset) {
            Button("Clear Usage History", role: .destructive) {
                do {
                    try AgentSession.usage.reset()
                    refreshUsage()
                } catch {
                    status = "Could not clear usage history."
                }
            }
        }
        .sheet(item: $editingProvider) { preset in
            ProviderKeyView(preset: preset, agent: settingsAgent)
        }
        .sheet(isPresented: $editingEndpoint, onDismiss: { settingsAgent.refreshSettings() }) {
            CustomEndpointView(agent: settingsAgent)
        }
        .sheet(item: $editingAgent) { agent in
            AgentConfigurationEditor(configuration: agent) { edited in
                if let index = settings.customAgents.firstIndex(where: { $0.id == edited.id }) {
                    settings.customAgents[index] = edited
                } else {
                    settings.agentPriority = settings.orderedAgents.map(\.id) + [edited.id]
                    settings.customAgents.append(edited)
                }
            }
        }
    }

    private var generalTab: some View {
        Form {
            Section("Autocomplete") {
                Toggle("Suggest from history and command specs", isOn: $settings.autocompleteEnabled)
                Toggle("Suggest with AI using recent commands", isOn: $settings.aiAutocompleteEnabled)
                    .disabled(!settings.autocompleteEnabled)
            }
            Section("Shortcuts") {
                LabeledContent("Ask Agent", value: "⌘↩ or ⌘K")
                LabeledContent("Ask About a Failed Command", value: "⌃↩")
                LabeledContent("Toggle Agent", value: "⌘L")
                LabeledContent("Quick Open", value: "⌘P")
            }
        }
        .formStyle(.grouped)
    }

    private var connectionsTab: some View {
        Form {
            Section("Agents") {
                ForEach(Array(settings.orderedAgents.enumerated()), id: \.element.id) { index, agent in
                    agentRow(agent, index: index)
                }
                Button("Add ACP Agent…") {
                    editingAgent = AgentLaunchConfiguration(name: "", executable: "")
                }
                Text("Raio starts with the first available agent. Select a different agent from the model menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("OpenCode Executable", text: $executable, prompt: Text("Locate automatically"))
                    .onSubmit(save)
                Text("An absolute path or one beginning with ~/. Applies next time OpenCode starts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Reset Saved Model Selections") {
                    do {
                        try AgentSession.preferences.reset()
                        status = "Saved model selections cleared."
                    } catch {
                        status = "Could not clear saved model selections."
                    }
                }
                Toggle("Redact secrets before model calls", isOn: .constant(true))
                    .disabled(true)
            }
            Section("HTTP Providers") {
                ForEach(Array(orderedProviders.enumerated()), id: \.element.id) { index, preset in
                    providerRow(preset, index: index)
                }
                Button("Configure Custom Endpoint…") { editingEndpoint = true }
                Text("The selected HTTP model has first priority for AI autocomplete. The provider order applies when Raio chooses a fallback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var usageTab: some View {
        Form {
            Section("Model Usage") {
                Toggle("Track model usage on this Mac", isOn: $settings.modelUsageEnabled)
                if usageUnavailable {
                    Text("Usage data could not be loaded.")
                        .foregroundStyle(.secondary)
                } else if usage.isEmpty {
                    Text("Model usage will appear after your first request.")
                        .foregroundStyle(.secondary)
                }
                ForEach(usage) { entry in
                    LabeledContent(entry.name) {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(entry.requests) requests")
                            if entry.requestsWithTokenCounts > 0 {
                                Text("\(entry.inputTokens) input · \(entry.outputTokens) output tokens")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .monospacedDigit()
                    }
                }
                if usageUnavailable || !usage.isEmpty {
                    Button("Clear Usage History…", role: .destructive) { confirmingReset = true }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        Form {
            Section("Ghostty Appearance Overrides") {
                Text("Raio applies these settings on top of your Ghostty configuration.")
                TextEditor(text: $appearance)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 140)
                    .accessibilityLabel("Ghostty appearance settings")
                Text("Enter one Ghostty option per line. For example, font-size = 15 or background = #171c23.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if !RAIO_SKIP_GHOSTTY
                Button("Apply Appearance") {
                    do {
                        try GhosttyRuntime.shared.saveAppearance(appearance)
                        appearingStatus = "Appearance applied."
                    } catch {
                        appearingStatus = error.localizedDescription
                    }
                }
                #endif
                if let appearingStatus { Text(appearingStatus).font(.caption).foregroundStyle(.secondary) }
            }
            if let configuration {
                Section("Ghostty Configuration") {
                    Button("Open Ghostty Configuration") { NSWorkspace.shared.open(configuration) }
                    Text(configuration.path).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var orderedProviders: [HTTPProviderPreset] {
        let custom = settingsAgent.customBaseURL.map { [OneShotCompletion.customPreset(baseURL: $0)] } ?? []
        let presets = HTTPPresets.all + custom
        var seen: Set<String> = []
        let prioritized = settings.httpProviderPriority.compactMap { id in presets.first { $0.id == id } }
        return (prioritized + presets).filter { seen.insert($0.id).inserted }
    }

    private func providerRow(_ preset: HTTPProviderPreset, index: Int) -> some View {
        HStack {
            Text(preset.displayName)
            Spacer()
            priorityControls(name: preset.displayName, index: index, count: orderedProviders.count) { destination in
                var order = orderedProviders.map(\.id)
                order.swapAt(index, destination)
                settings.httpProviderPriority = order
            }
            Button("Set API Key…") { editingProvider = preset }
        }
        .buttonStyle(.borderless)
    }

    private func priorityControls(name: String, index: Int, count: Int, move: @escaping (Int) -> Void) -> some View {
        Group {
            Button { move(index - 1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .accessibilityLabel("Raise \(name) priority")
            Button { move(index + 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == count - 1)
                .accessibilityLabel("Lower \(name) priority")
        }
    }

    private func agentRow(_ agent: AgentLaunchConfiguration, index: Int) -> some View {
        HStack {
            Text(agent.name)
            Spacer()
            priorityControls(name: agent.name, index: index, count: settings.orderedAgents.count) {
                moveAgent(from: index, to: $0)
            }
            if agent.id != AgentLaunchConfiguration.openCodeID {
                Button("Edit") { editingAgent = agent }
                Button(role: .destructive) {
                    settings.customAgents.removeAll { $0.id == agent.id }
                    settings.agentPriority.removeAll { $0 == agent.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .accessibilityLabel("Remove \(agent.name)")
            }
        }
        .buttonStyle(.borderless)
    }

    private func moveAgent(from index: Int, to destination: Int) {
        var order = settings.orderedAgents.map(\.id)
        guard order.indices.contains(index), order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
        settings.agentPriority = order
    }

    private func refreshUsage() {
        do {
            usage = try AgentSession.usage.snapshot()
            usageUnavailable = false
        } catch {
            usage = []
            usageUnavailable = true
        }
    }

    private var configuration: URL? {
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
        }
        return RaioPaths.ghosttyConfigCandidates(home: Self.home, xdgConfigHome: xdg).last {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    private func save() {
        let path = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (path as NSString).expandingTildeInPath
        guard path.isEmpty || expanded.hasPrefix("/"), !path.utf8.contains(0) else {
            status = "Enter an absolute path or a path beginning with ~/."
            return
        }
        var latest = SettingsStore.load(from: Self.url)
        latest.openCodeExecutable = path.isEmpty ? nil : path
        latest.customAgents = settings.customAgents
        latest.agentPriority = settings.agentPriority
        latest.httpProviderPriority = settings.httpProviderPriority
        latest.modelUsageEnabled = settings.modelUsageEnabled
        latest.autocompleteEnabled = settings.autocompleteEnabled
        latest.aiAutocompleteEnabled = settings.aiAutocompleteEnabled
        do {
            try SettingsStore.save(latest, to: Self.url)
            settings = latest
            status = "Settings saved."
            NotificationCenter.default.post(name: .raioSettingsChanged, object: nil)
        } catch {
            status = "Could not save settings."
        }
    }
}

private struct AgentConfigurationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var configuration: AgentLaunchConfiguration
    @State private var arguments = ""
    let save: (AgentLaunchConfiguration) -> Void

    var body: some View {
        Form {
            TextField("Name", text: $configuration.name)
            TextField("Executable", text: $configuration.executable, prompt: Text("Path or executable name"))
            TextField("Arguments, one per line", text: $arguments, axis: .vertical)
                .lineLimit(3...6)
            Text("Use a local ACP-compatible agent or adapter. Configure credentials in the agent before connecting.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(configuration.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || configuration.executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear { arguments = configuration.arguments.joined(separator: "\n") }
    }

    private func finish() {
        configuration.name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.executable = configuration.executable.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.arguments = arguments.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !configuration.executable.utf8.contains(0),
              configuration.arguments.allSatisfy({ !$0.utf8.contains(0) })
        else { return }
        save(configuration)
        dismiss()
    }
}

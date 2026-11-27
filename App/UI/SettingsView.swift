import AppKit
import RaioAgent
import RaioCore
import SwiftUI

extension Notification.Name {
    static let raioSettingsChanged = Notification.Name("sh.raio.app.settingsChanged")
}

struct SettingsView: View {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let url = RaioPaths.settingsFile(home: home)

    private enum Page: String, CaseIterable {
        case general = "General"
        case appearance = "Appearance"
        case connections = "AI Connections"
        case usage = "Usage"

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .appearance: "circle.lefthalf.filled"
            case .connections: "point.3.connected.trianglepath.dotted"
            case .usage: "chart.bar"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.general
    @State private var theme = TerminalAppearance()
    private var showingDialog: Bool { editingProvider != nil || editingEndpoint || editingAgent != nil }
    private var foreground: Color { theme.foreground }
    private var muted: Color { foreground.opacity(0.66) }

    @State private var settings = SettingsStore.load(from: Self.url)
    @State private var executable = ""
    @State private var appearance = ""
    @State private var appearingStatus: String?
    @State private var settingsAgent = AgentSession()
    @State private var editingProvider: HTTPProviderPreset?
    @State private var editingEndpoint = false
    @State private var status: String?
    @State private var editingAgent: AgentLaunchConfiguration?
    @State private var inventoryRefresh = UUID()

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Settings")
                    .fontWeight(.semibold)
                    .padding(.bottom, 19)
                    .padding(.leading, 9)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Page.allCases, id: \.self) { destination in
                    Button {
                        page = destination
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: destination.icon).frame(width: 18)
                            Text(destination.rawValue).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 9)
                        .background(foreground.opacity(page == destination ? 0.13 : 0))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(page == destination ? foreground : muted)
                    .accessibilityAddTraits(page == destination ? .isSelected : [])
                }
                Spacer()
            }
            .padding(18)
            .frame(width: 216)
            .background(foreground.opacity(0.045))

            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue)
                    .font(.system(size: 25, weight: .medium, design: .monospaced))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 23)
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        switch page {
                        case .general: generalTab
                        case .appearance: appearanceTab
                        case .connections: connectionsTab
                        case .usage: usageTab
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 24)
                }
                HStack {
                    if let status { Text(status).foregroundStyle(muted) }
                    Spacer()
                    Button("Save Changes", action: save).keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 13)
                .background(foreground.opacity(0.05))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(theme.font)
        .foregroundStyle(foreground)
        .tint(foreground)
        .buttonStyle(TerminalActionStyle())
        .toggleStyle(SettingsToggleStyle())
        .textFieldStyle(.plain)
        .background(theme.background)
        .frame(width: 735, height: 565)
        .disabled(showingDialog)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: page)
        .overlay { settingsDialog }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showingDialog)
        .onAppear {
            settings = SettingsStore.load(from: Self.url)
            executable = settings.openCodeExecutable ?? ""
            settingsAgent.refreshSettings()
            #if !RAIO_SKIP_GHOSTTY
            appearance = (try? String(contentsOf: GhosttyRuntime.appearanceFile, encoding: .utf8)) ?? ""
            theme = GhosttyRuntime.shared.appearance
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .raioSettingsChanged)) { _ in settingsAgent.refreshSettings() }
    }

    @ViewBuilder
    private var settingsDialog: some View {
        if let preset = editingProvider {
            let close = { editingProvider = nil as HTTPProviderPreset? }
            TerminalDialog(appearance: theme, title: preset.displayName + " API Key", close: close) {
                ProviderKeyView(preset: preset, agent: settingsAgent, close: close)
            }
        } else if editingEndpoint {
            let close = {
                editingEndpoint = false
                settingsAgent.refreshSettings()
            }
            TerminalDialog(appearance: theme, title: "Custom endpoint", close: close) {
                CustomEndpointView(agent: settingsAgent, close: close)
            }
        } else if let agent = editingAgent {
            let close = { editingAgent = nil as AgentLaunchConfiguration? }
            TerminalDialog(appearance: theme, title: "Local agent", close: close) {
                AgentConfigurationEditor(configuration: agent, close: close) { edited in
                    if let index = settings.customAgents.firstIndex(where: { $0.id == edited.id }) {
                        settings.customAgents[index] = edited
                    } else {
                        settings.agentPriority = AgentSession.configuredAgents(settings).map(\.id) + [edited.id]
                        settings.customAgents.append(edited)
                    }
                }
            }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            settingsGroup("Autocomplete") {
                Toggle("Suggest from history and command specs", isOn: $settings.autocompleteEnabled)
                Toggle("Suggest with AI using recent commands", isOn: $settings.aiAutocompleteEnabled)
                    .disabled(!settings.autocompleteEnabled)
            }
            settingsGroup("Quick Terminal") {
                HStack(spacing: 8) {
                    ForEach(QuickTerminalEdge.allCases, id: \.self) { edge in
                        Button {
                            settings.quickTerminalEdge = edge
                        } label: {
                            Label(edge.rawValue.capitalized,
                                  systemImage: settings.quickTerminalEdge == edge ? "checkmark.circle.fill" : "circle")
                        }
                        .accessibilityAddTraits(settings.quickTerminalEdge == edge ? .isSelected : [])
                    }
                }
                Text("Control + ` shows or hides Quick Terminal from any app.").font(.caption).foregroundStyle(muted)
            }
            settingsGroup("Privacy") {
                Toggle("Track model usage on this Mac", isOn: $settings.modelUsageEnabled)
            }
            settingsGroup("Shortcuts") {
                shortcutRow("Ask AI", keys: "⌘A")
                shortcutRow("Ask Why It Failed", keys: "⇧⌘A")
                shortcutRow("Settings", keys: "⌘S")
                shortcutRow("New Tab", keys: "⌘T")
                shortcutRow("New Window", keys: "⌘N")
                shortcutRow("Split Right / Down", keys: "⌘D / ⇧⌘D")
                shortcutRow("Toggle Agent", keys: "⌘L")
                shortcutRow("Quick Open", keys: "⌘P")
                shortcutRow("Find Folder", keys: "⌘O")
            }
        }
    }

    private func shortcutRow(_ title: String, keys: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 10)
            Text(keys).foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine)
    }

    private var connectionsTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            settingsGroup("Agents") {
                ForEach(Array(AgentSession.configuredAgents(settings).enumerated()), id: \.element.id) { index, agent in
                    agentRow(agent, index: index)
                }
                Button("Add ACP Agent…") {
                    editingAgent = AgentLaunchConfiguration(name: "", executable: "")
                }
                Text("Raio starts with the first available agent. Installed agents can use their existing CLI sign-ins.")
                    .font(.caption)
                    .foregroundStyle(muted)

                TextField("OpenCode Executable", text: $executable, prompt: Text("Locate automatically"))
                    .onSubmit(save)
                Text("An absolute path or one beginning with ~/. Applies next time OpenCode starts.")
                    .font(.caption)
                    .foregroundStyle(muted)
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
            settingsGroup("HTTP Providers") {
                ForEach(Array(orderedProviders.enumerated()), id: \.element.id) { index, preset in
                    providerRow(preset, index: index)
                }
                Button("Configure Custom Endpoint…") { editingEndpoint = true }
                Text("The selected HTTP model has first priority for AI autocomplete. The provider order applies when Raio chooses a fallback.")
                    .font(.caption)
                    .foregroundStyle(muted)
            }
        }
    }

    private var usageTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            settingsGroup("Plan Usage") {
                ForEach(AgentSession.inventory.limits + AgentSession.inventory.openCodeGoLimits) { limit in
                    let plan = limit.plan.map { " · " + $0.capitalized } ?? ""
                    LabeledContent(limit.name + plan + windowLabel(limit.durationMinutes)) {
                        Text(limit.remainingPercent.formatted(.number.precision(.fractionLength(0 ... 1))) + "% remaining")
                    }
                }
                let providers = AgentSession.inventory.connected.merging(AgentSession.inventory.signedInWithoutSession) { ready, _ in ready }
                ForEach(providers.keys.sorted(), id: \.self) { id in
                    if let name = providers[id], id != "codex" || AgentSession.inventory.limits.isEmpty {
                        if id != "opencode" || AgentSession.inventory.openCodeGoLimits.isEmpty {
                            LabeledContent(name, value: providerUsageDetail(id))
                        }
                    }
                }
                if AgentSession.inventory.loading {
                    TerminalProgress(label: "Checking local connections…").foregroundStyle(muted)
                } else if providers.isEmpty && AgentSession.inventory.openCodeGoLimits.isEmpty {
                    Text("No connected plan reports remaining usage.").foregroundStyle(muted)
                }
                Button("Refresh", systemImage: "arrow.clockwise") { inventoryRefresh = UUID() }
                    .disabled(AgentSession.inventory.loading)
            }
            settingsGroup("Available Models") {
                let models = settingsAgent.availableModels.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
                ForEach(models) { model in
                    let source = model.presetID.flatMap(HTTPPresets.named)?.displayName
                        ?? settingsAgent.availableAgents.first(where: { $0.id == model.agentID })?.name
                        ?? "Custom"
                    LabeledContent(model.displayName, value: source)
                }
                if models.isEmpty && !AgentSession.inventory.loading {
                    Text("No models found. Check AI Connections.").foregroundStyle(muted)
                }
            }
        }
        .task(id: inventoryRefresh) { await AgentSession.refreshInventory() }
    }

    private func providerUsageDetail(_ id: String) -> String {
        switch id {
        case "antigravity", "kimi": "Quota in /usage"
        case "cursor": AgentSession.inventory.signedInWithoutSession[id] == nil ? "Quota in Cursor settings" : "Signed in · quota in Cursor settings"
        default: "Quota unavailable"
        }
    }

    private func windowLabel(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "" }
        if minutes.isMultiple(of: 1_440) { return " · \(minutes / 1_440)d" }
        if minutes.isMultiple(of: 60) { return " · \(minutes / 60)h" }
        return " · \(minutes)m"
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 26) {
            settingsGroup("Ghostty Appearance Overrides") {
                Text("Raio applies these settings on top of your Ghostty configuration.")
                TextEditor(text: $appearance)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 140)
                    .background(foreground.opacity(0.07))
                    .accessibilityLabel("Ghostty appearance settings")
                Text("Enter one Ghostty option per line. For example, font-size = 15 or background = #171c23.")
                    .font(.caption)
                    .foregroundStyle(muted)
                #if !RAIO_SKIP_GHOSTTY
                Button("Apply Appearance") {
                    do {
                        try GhosttyRuntime.shared.saveAppearance(appearance)
                        theme = GhosttyRuntime.shared.appearance
                        appearingStatus = "Appearance applied."
                    } catch {
                        appearingStatus = error.localizedDescription
                    }
                }
                #endif
                if let appearingStatus { Text(appearingStatus).font(.caption).foregroundStyle(muted) }
            }
            if let configuration {
                settingsGroup("Ghostty Configuration") {
                    Button("Open Ghostty Configuration") { NSWorkspace.shared.open(configuration) }
                    Text(configuration.path).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Rectangle().fill(foreground.opacity(0.15)).frame(height: 1)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .buttonStyle(TerminalActionStyle())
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
            priorityControls(name: agent.name, index: index, count: AgentSession.configuredAgents(settings).count) {
                moveAgent(from: index, to: $0)
            }
            if settings.customAgents.contains(where: { $0.id == agent.id }) {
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
        .buttonStyle(TerminalActionStyle())
    }

    private func moveAgent(from index: Int, to destination: Int) {
        var order = AgentSession.configuredAgents(settings).map(\.id)
        guard order.indices.contains(index), order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
        settings.agentPriority = order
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
        latest.quickTerminalEdge = settings.quickTerminalEdge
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

private struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack {
                configuration.label
                Spacer()
                Text(configuration.isOn ? "[ on ]" : "[ off ]")
                    .opacity(configuration.isOn ? 1 : 0.65)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.automatic)
        }
    }
}

private struct AgentConfigurationEditor: View {
    @State var configuration: AgentLaunchConfiguration
    @State private var arguments = ""
    let close: () -> Void
    let save: (AgentLaunchConfiguration) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: $configuration.name)
                .padding(8).background(.foreground.opacity(0.08))
            TextField("Executable", text: $configuration.executable, prompt: Text("Path or executable name"))
                .padding(8).background(.foreground.opacity(0.08))
            TextField("Arguments, one per line", text: $arguments, axis: .vertical)
                .lineLimit(3...6)
                .padding(8).background(.foreground.opacity(0.08))
            Text("Use a local ACP-compatible agent or adapter. Configure credentials in the agent before connecting.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Done", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(configuration.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || configuration.executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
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
        close()
    }
}

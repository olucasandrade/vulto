import AppKit
import VultoAgent
import VultoCore
import SwiftUI

extension Notification.Name {
    static let vultoSettingsChanged = Notification.Name("sh.vulto.app.settingsChanged")
}

struct SettingsView: View {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let url = VultoPaths.settingsFile(home: home)

    private enum Page: String, CaseIterable {
        case general = "General"
        case appearance = "Appearance"
        case connections = "AI Connections"
        case shortcuts = "Shortcuts"

        var shortcut: VultoShortcut {
            switch self {
            case .general: .generalPage
            case .appearance: .appearancePage
            case .connections: .connectionsPage
            case .shortcuts: .shortcutsPage
            }
        }

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .appearance: "circle.lefthalf.filled"
            case .connections: "sparkle"
            case .shortcuts: "keyboard"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shortcuts = ShortcutSettings.shared
    @State private var recording: Recording?
    @State private var shortcutStatus: String?

    private struct Recording: Equatable {
        let action: VultoShortcut
        let index: Int
    }

    @State private var page = Page.general
    @State private var theme = TerminalAppearance()
    private var showingDialog: Bool { editingProvider != nil || editingEndpoint || editingAgent != nil }
    private var foreground: Color { theme.foreground }
    private var muted: Color { theme.muted }
    private var rule: Color { theme.rule }

    @State private var settings = SettingsStore.load(from: Self.url)
    @State private var executable = ""
    @State private var appearance = ""
    @State private var appearingStatus: String?
    @State private var settingsAgent = AgentSession()
    @State private var editingProvider: HTTPProviderPreset?
    @State private var editingEndpoint = false
    @State private var status: String?
    @State private var editingAgent: AgentLaunchConfiguration?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().scaledToFit()
                        .frame(width: 25, height: 25)
                        .accessibilityHidden(true)
                    Text("Settings")
                        .fontWeight(.semibold)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
                ForEach(Page.allCases, id: \.self) { destination in
                    Button {
                        page = destination
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: destination.icon).frame(width: 16)
                                .accessibilityHidden(true)
                            Text(destination.rawValue).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .fontWeight(page == destination ? .semibold : .regular)
                        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    }
                    .vultoShortcut(destination.shortcut)
                    .buttonStyle(TerminalActionStyle(quiet: true))
                    .background(foreground.opacity(page == destination ? 0.12 : 0),
                                in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(page == destination ? foreground : muted)
                    .accessibilityAddTraits(page == destination ? .isSelected : [])
                }
                Spacer()
            }
            .padding(14)
            .frame(width: 184)
            .background(foreground.opacity(0.04))
            .overlay(alignment: .trailing) { rule.frame(width: 1).allowsHitTesting(false) }

            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue)
                    .font(theme.font(at: 25).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 26)
                    .padding(.top, 18)
                    .padding(.bottom, 17)
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        switch page {
                        case .general: generalTab
                        case .appearance: appearanceTab
                        case .connections: connectionsTab
                        case .shortcuts: shortcutsTab
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 24)
                }
                HStack {
                    if let status = page == .shortcuts ? shortcutStatus : status { Text(status).font(.callout).foregroundStyle(muted) }
                    Spacer()
                    if page == .shortcuts {
                        if recording != nil {
                            Button("Cancel Recording", action: cancelRecording)
                                .help("Cancel Recording (\(shortcuts.label(.cancelRecording)))")
                        } else {
                            Button("Restore All Defaults") {
                                shortcutStatus = shortcuts.reset()
                            }
                            .vultoShortcut(.resetShortcuts)
                            .disabled(shortcuts.overrides.isEmpty)
                        }
                    } else {
                        Button(action: save) {
                            Text("Save Changes").fontWeight(.semibold).foregroundStyle(theme.background)
                        }
                        .buttonStyle(TerminalActionStyle(filled: true))
                        .vultoShortcut(.saveSettings)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 11)
                .background(foreground.opacity(0.035))
                .overlay(alignment: .top) { rule.frame(height: 1).allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(theme.font)
        .foregroundStyle(foreground)
        .tint(theme.accent)
        .buttonStyle(TerminalActionStyle())
        .toggleStyle(SettingsToggleStyle(theme: theme))
        .textFieldStyle(.plain)
        .background(theme.background)
        .frame(width: 735, height: 565)
        .disabled(showingDialog)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: page)
        .background {
            WindowShortcutHandler(shortcut: .closeSettings) { window in
                guard !showingDialog else { return false }
                window.close()
                return true
            }
            .frame(width: 0, height: 0)
        }
        .overlay { settingsDialog }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showingDialog)
        .onAppear {
            settings = SettingsStore.load(from: Self.url)
            executable = settings.openCodeExecutable ?? ""
            settingsAgent.refreshSettings()
            #if !VULTO_SKIP_GHOSTTY
            appearance = (try? String(contentsOf: GhosttyRuntime.appearanceFile, encoding: .utf8)) ?? ""
            theme = GhosttyRuntime.shared.appearance
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .vultoSettingsChanged)) { _ in settingsAgent.refreshSettings() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cancelRecording() }
        .onDisappear { cancelRecording() }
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
        VStack(alignment: .leading, spacing: 21) {
            Toggle("Show command activity", isOn: $settings.showCommandActivity)
                .toggleStyle(SettingsToggleStyle(theme: theme, shortcut: .toggleActivity))
            settingsGroup("Autocomplete") {
                Toggle("Show inline suggestions", isOn: $settings.autocompleteEnabled)
                    .toggleStyle(SettingsToggleStyle(theme: theme, shortcut: .toggleAutocomplete))
                Toggle("Use AI for autocomplete", isOn: $settings.aiAutocompleteEnabled)
                    .toggleStyle(SettingsToggleStyle(theme: theme, shortcut: .toggleAICompletion))
                    .help("Uses the current directory and recent commands with secrets removed.")
                    .disabled(!settings.autocompleteEnabled)
            }
            settingsGroup("Quick Terminal") {
                HStack(spacing: 6) {
                    ForEach(QuickTerminalEdge.allCases, id: \.self) { edge in
                        let selected = settings.quickTerminalEdge == edge
                        Button {
                            settings.quickTerminalEdge = edge
                        } label: {
                            Label(edge.rawValue.capitalized,
                                  systemImage: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? theme.background : foreground)
                        }
                        .vultoShortcut(quickTerminalShortcut(for: edge))
                        .buttonStyle(TerminalActionStyle(filled: selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Text("\(shortcuts.label(.quickTerminal)) shows or hides Quick Terminal from any app.").font(.caption).foregroundStyle(muted)
            }
        }
    }

    private func quickTerminalShortcut(for edge: QuickTerminalEdge) -> VultoShortcut {
        switch edge {
        case .top: .quickTop
        case .bottom: .quickBottom
        case .left: .quickLeft
        case .right: .quickRight
        }
    }

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 21) {
            Text("Select a shortcut and press the replacement. Changes apply immediately.")
                .font(.caption).foregroundStyle(muted)
            ForEach(ShortcutScope.allCases, id: \.self) { scope in
                settingsGroup(scope.rawValue) {
                    ForEach(VultoShortcut.allCases.filter { $0.scope == scope }) { action in
                        shortcutRow(action)
                    }
                }
            }
            if configuration != nil {
                Text("Terminal keybindings such as copy, paste, and scroll are also available in the Ghostty configuration.")
                    .font(.caption).foregroundStyle(muted)
            }
        }
    }

    private func shortcutRow(_ action: VultoShortcut) -> some View {
        let strokes = shortcuts.bindings(action)
        return HStack(spacing: 6) {
            Text(action.title)
            Spacer(minLength: 10)
            ForEach(strokes.indices, id: \.self) { index in
                let selected = recording == Recording(action: action, index: index)
                Button {
                    record(action, index: index)
                } label: {
                    TerminalShortcutHint(keys: selected ? "Press keys…" : strokes[index].label)
                }
                .buttonStyle(TerminalActionStyle(quiet: !selected))
                .accessibilityLabel("Change \(action.title) shortcut")
                .accessibilityValue(selected ? "Recording" : strokes[index].label)
            }
            Button {
                cancelRecording()
                shortcutStatus = shortcuts.set(action.defaults, for: action)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(TerminalActionStyle(quiet: true))
            .accessibilityLabel("Restore default shortcuts for \(action.title)")
            .help("Restore defaults")
            .disabled(shortcuts.overrides[action.rawValue] == nil)
        }
    }

    private func record(_ action: VultoShortcut, index: Int) {
        recording = Recording(action: action, index: index)
        shortcutStatus = nil
        shortcuts.startRecording { event in
            if shortcuts.matches(.cancelRecording, event) {
                cancelRecording()
                return
            }
            guard let stroke = ShortcutStroke(event: event) else {
                shortcutStatus = "Press a key with the desired modifiers."
                return
            }
            let hasModifier = !stroke.modifiers.intersection([.command, .control, .option]).isEmpty
            let isPrintable = stroke.key.unicodeScalars.first.map { (32...126).contains($0.value) || $0.properties.isAlphabetic } == true
            if !hasModifier, action.scope == .app || isPrintable {
                shortcutStatus = "Include Command, Control, or Option with this key."
                return
            }
            var strokes = shortcuts.bindings(action)
            strokes[index] = stroke
            shortcutStatus = shortcuts.set(strokes, for: action)
            if shortcutStatus == nil { cancelRecording() }
        }
    }

    private func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        shortcuts.stopRecording()
    }

    private var connectionsTab: some View {
        VStack(alignment: .leading, spacing: 21) {
            settingsGroup("Agents") {
                let agents = AgentSession.configuredAgents(settings)
                VStack(spacing: 2) {
                    ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                        agentRow(agent, index: index, count: agents.count)
                        if index < agents.count - 1 { rule.frame(height: 1) }
                    }
                }
                Button("Add ACP Agent…") {
                    editingAgent = AgentLaunchConfiguration(name: "", executable: "")
                }
                .vultoShortcut(.addAgent)
                Text("Vulto starts with the first available agent. Installed agents can use their existing CLI sign-ins.")
                    .font(.caption)
                    .foregroundStyle(muted)

                VStack(alignment: .leading, spacing: 5) {
                    Text("OpenCode Executable").font(.callout.weight(.medium))
                    TextField("OpenCode Executable", text: $executable,
                              prompt: Text("Locate automatically").foregroundColor(muted))
                        .font(theme.font)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(foreground.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(rule).allowsHitTesting(false) }
                }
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
                .vultoShortcut(.resetModels)
                Toggle("Redact secrets before model calls", isOn: .constant(true))
                    .disabled(true)
            }
            settingsGroup("HTTP Providers") {
                let providers = orderedProviders
                VStack(spacing: 2) {
                    ForEach(Array(providers.enumerated()), id: \.element.id) { index, preset in
                        providerRow(preset, index: index, count: providers.count)
                        if index < providers.count - 1 { rule.frame(height: 1) }
                    }
                }
                Button("Configure Custom Endpoint…") { editingEndpoint = true }
                    .vultoShortcut(.configureEndpoint)
                Text("The selected HTTP model has first priority for AI autocomplete. The provider order applies when Vulto chooses a fallback.")
                    .font(.caption)
                    .foregroundStyle(muted)
            }
        }
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 21) {
            #if !VULTO_SKIP_GHOSTTY
            settingsGroup("Terminal Theme") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(TerminalTheme.allCases) { preset in themeTile(preset) }
                }
                Button("Use Ghostty Configuration") { applyTheme(nil) }
                    .vultoShortcut(.useGhostty)
                    .foregroundStyle(theme.theme == nil ? theme.accent : muted)
                    .accessibilityAddTraits(theme.theme == nil ? .isSelected : [])
            }
            #endif
            settingsGroup("Ghostty Appearance Overrides") {
                Text("Presets set terminal colors. Font, padding, and cursor style follow your Ghostty settings and the overrides below.")
                TextEditor(text: $appearance)
                    .font(theme.font)
                    .foregroundStyle(foreground)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 140)
                    .padding(8)
                    .background(foreground.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(rule).allowsHitTesting(false) }
                    .accessibilityLabel("Ghostty appearance settings")
                Text("Enter one Ghostty option per line, such as font-size = 15. To set custom colors, use Ghostty Configuration above.")
                    .font(.caption)
                    .foregroundStyle(muted)
                #if !VULTO_SKIP_GHOSTTY
                Button("Apply Appearance") {
                    do {
                        try GhosttyRuntime.shared.saveAppearance(appearance)
                        theme = GhosttyRuntime.shared.appearance
                        appearingStatus = "Appearance applied."
                    } catch {
                        appearingStatus = error.localizedDescription
                    }
                }
                .vultoShortcut(.applyAppearance)
                #endif
                if let appearingStatus { Text(appearingStatus).font(.caption).foregroundStyle(muted) }
            }
            if let configuration {
                settingsGroup("Ghostty Configuration") {
                    Button("Open Ghostty Configuration") { NSWorkspace.shared.open(configuration) }
                        .vultoShortcut(.openGhostty)
                    Text(configuration.path).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }

    #if !VULTO_SKIP_GHOSTTY
    private func themeTile(_ preset: TerminalTheme) -> some View {
        let colors = preset.colors
        let selected = theme.theme == preset
        let shape = RoundedRectangle(cornerRadius: 6)
        return Button { applyTheme(preset) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("›").foregroundStyle(TerminalTheme.color(colors.accent))
                    Text("Aa").foregroundStyle(TerminalTheme.color(colors.text))
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark")
                            .imageScale(.small)
                            .foregroundStyle(TerminalTheme.color(colors.accent))
                            .accessibilityHidden(true)
                    }
                }
                Text(preset.name).fontWeight(.semibold).lineLimit(1)
                Text(preset.subtitle).font(.caption2)
                    .foregroundStyle(TerminalTheme.color(colors.muted)).lineLimit(1)
            }
            .foregroundStyle(TerminalTheme.color(colors.text))
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TerminalTheme.color(colors.canvas), in: shape)
            .overlay {
                shape.strokeBorder(TerminalTheme.color(selected ? colors.accent : colors.line))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityHint(preset.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func applyTheme(_ preset: TerminalTheme?) {
        do {
            try GhosttyRuntime.shared.selectTheme(preset)
            theme = GhosttyRuntime.shared.appearance
            appearingStatus = nil
        } catch {
            appearingStatus = error.localizedDescription
        }
    }
    #endif

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                rule.frame(height: 1)
            }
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

    private func providerRow(_ preset: HTTPProviderPreset, index: Int, count: Int) -> some View {
        HStack {
            Text(preset.displayName)
            Spacer()
            priorityControls(name: preset.displayName, index: index, count: count) { destination in
                var order = orderedProviders.map(\.id)
                order.swapAt(index, destination)
                settings.httpProviderPriority = order
            }
            Button("Set API Key…") { editingProvider = preset }
        }
        .buttonStyle(TerminalActionStyle())
    }

    private func priorityControls(name: String, index: Int, count: Int, move: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { move(index - 1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .accessibilityLabel("Raise \(name) priority")
            Button { move(index + 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == count - 1)
                .accessibilityLabel("Lower \(name) priority")
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(TerminalActionStyle(quiet: true))
    }

    private func agentRow(_ agent: AgentLaunchConfiguration, index: Int, count: Int) -> some View {
        HStack {
            Text(agent.name)
            Spacer()
            priorityControls(name: agent.name, index: index, count: count) {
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
        return VultoPaths.ghosttyConfigCandidates(home: Self.home, xdgConfigHome: xdg).last {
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
        latest.showCommandActivity = settings.showCommandActivity
        latest.quickTerminalEdge = settings.quickTerminalEdge
        latest.autocompleteEnabled = settings.autocompleteEnabled
        latest.aiAutocompleteEnabled = settings.aiAutocompleteEnabled
        do {
            try SettingsStore.save(latest, to: Self.url)
            settings = latest
            status = "Settings saved."
            NotificationCenter.default.post(name: .vultoSettingsChanged, object: nil)
        } catch {
            status = "Could not save settings."
        }
    }
}

private struct SettingsToggleStyle: ToggleStyle {
    let theme: TerminalAppearance
    var shortcut: VultoShortcut?
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack {
                configuration.label
                Spacer()
                Capsule()
                    .fill(theme.foreground.opacity(configuration.isOn ? 0.88 : 0.15))
                    .frame(width: 31, height: 17)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? theme.background : theme.foreground.opacity(0.68))
                            .frame(width: 11, height: 11)
                            .padding(3)
                    }
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .vultoShortcut(shortcut)
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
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
                Button("Cancel", action: close)
                Button("Done", action: finish)
                    .vultoShortcut(.confirmDialog)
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

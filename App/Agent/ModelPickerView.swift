import VultoAgent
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
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .opacity(0.7)
                    .accessibilityHidden(true)
            }
        }
        .anchorPreference(key: ModelButtonAnchor.self, value: .bounds) { $0 }
        .disabled(agent.activeTurn != nil || agent.changingModel)
        .vultoShortcut(.modelPicker)
        .help("Switch model or agent")
    }
}

struct ModelDropdown: View {
    @Environment(WindowSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var highlightedID: ModelDescriptor.ID?
    @State private var shortcuts = ShortcutSettings.shared
    @FocusState private var focused: Bool
    let anchor: Anchor<CGRect>

    private var agent: AgentSession { session.agent }
    private var foreground: Color { session.terminalAppearance.foreground }
    private var muted: Color { session.terminalAppearance.muted }

    private var rowHeight: CGFloat { max(27, session.terminalAppearance.fontSize + 14) }
    private var searchHeight: CGFloat { max(30, session.terminalAppearance.fontSize + 17) }

    var body: some View {
        GeometryReader { geometry in
            let button = geometry[anchor]
            let models = agent.availableModels
            let matches = models.filter { query.isEmpty || name($0).localizedStandardContains(query) }
                .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
            let rowCount = max(1, min(models.count, 8) + (AgentSession.inventory.loading ? 1 : 0))
            let contentHeight = searchHeight + 26 + CGFloat(rowCount) * (rowHeight + 3)
            let width = max(0, min(380, geometry.size.width - 20))
            let above = max(0, button.minY - 16)
            let below = max(0, geometry.size.height - button.maxY - 16)
            let opensAbove = above >= min(280, contentHeight) || above >= below
            let height = min(280, contentHeight, opensAbove ? above : below)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
                content(matches: matches)
                    .frame(width: width, height: height, alignment: .topLeading)
                    .background(session.terminalAppearance.panel, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(session.terminalAppearance.rule).allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.42), radius: 14, y: 5)
                    .offset(x: max(10, min(button.minX, geometry.size.width - width - 10)),
                            y: opensAbove ? button.minY - height - 6 : button.maxY + 6)
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .bottomLeading)))
        .task {
            focused = true
            await AgentSession.refreshInventory()
        }
    }

    private func content(matches: [ModelDescriptor]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField("Filter models", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                TerminalShortcutHint(keys: "\(shortcuts.label(.modelPrevious)) \(shortcuts.label(.modelNext))  \(shortcuts.label(.modelSelect))")
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: searchHeight)
            .background(session.terminalAppearance.control, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(foreground.opacity(focused ? 0.26 : 0.12))
                    .allowsHitTesting(false)
            }

            ScrollViewReader { scroll in
                ScrollView {
                    modelRows(matches: matches)
                }
                .onChange(of: highlightedID) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
                .onChange(of: query) { _, _ in
                    highlightedID = nil
                    if let first = matches.first { scroll.scrollTo(first.id, anchor: .top) }
                }
            }
        }
        .font(session.terminalAppearance.font)
        .foregroundStyle(foreground)
        .padding(9)
        .background {
            WindowShortcutHandler(shortcut: .modelSelect) { _ in
                guard let match = highlightedModel(in: matches) else { return false }
                pick(match)
                return true
            }
            WindowShortcutHandler(shortcut: .modelPrevious) { _ in moveHighlight(by: -1, in: matches) }
            WindowShortcutHandler(shortcut: .modelNext) { _ in moveHighlight(by: 1, in: matches) }
        }
    }

    private func modelRows(matches: [ModelDescriptor]) -> some View {
        let highlighted = highlightedModel(in: matches)?.id
        return LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(matches) { model in
                let selected = model.id == agent.selectedModelID
                Button { pick(model) } label: {
                    HStack(spacing: 8) {
                        Text(name(model)).lineLimit(1)
                        Spacer(minLength: 0)
                        if selected {
                            Image(systemName: "checkmark")
                                .imageScale(.small)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(TerminalActionStyle(quiet: true))
                .frame(minHeight: rowHeight)
                .background(model.id == highlighted ? session.terminalAppearance.selection : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(model.id)
            }
            if AgentSession.inventory.loading {
                TerminalProgress(label: "Discovering models…")
                    .foregroundStyle(muted)
                    .padding(.horizontal, 8)
                    .frame(minHeight: rowHeight)
            } else if matches.isEmpty {
                Text(query.isEmpty ? "No models available. Check AI Connections in Settings." : "No matching models")
                    .foregroundStyle(muted)
                    .padding(.horizontal, 8)
                    .frame(minHeight: rowHeight)
            }
        }
    }

    private func highlightedModel(in matches: [ModelDescriptor]) -> ModelDescriptor? {
        matches.first { $0.id == highlightedID } ?? matches.first
    }

    private func moveHighlight(by offset: Int, in matches: [ModelDescriptor]) -> Bool {
        guard let id = highlightedModel(in: matches)?.id,
              let index = matches.firstIndex(where: { $0.id == id }) else { return false }
        highlightedID = matches[min(max(0, index + offset), matches.count - 1)].id
        return true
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
                .task { inputFocused = true }
            Text("Vulto stores this key in your Mac’s Keychain.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { close() }
                Button("Save Key", action: save)
                    .vultoShortcut(.confirmDialog)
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
                Button("Cancel") { close() }
                Button("Save Endpoint") { save() }
                    .vultoShortcut(.confirmDialog)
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

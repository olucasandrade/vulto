import AppKit
import RaioCore
import SwiftUI

extension Notification.Name {
    static let raioSettingsChanged = Notification.Name("sh.raio.app.settingsChanged")
}

struct SettingsView: View {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let url = RaioPaths.settingsFile(home: home)

    @State private var settings = SettingsStore.load(from: Self.url)
    @State private var executable = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section("Agent") {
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
            Section("Autocomplete") {
                Toggle("Suggest from history and command specs", isOn: $settings.autocompleteEnabled)
                Toggle("Suggest with a model", isOn: $settings.aiAutocompleteEnabled)
                    .disabled(!settings.autocompleteEnabled)
            }
            Section("Ghostty Configuration") {
                Text("Ghostty controls terminal fonts, themes, cursor, and keybindings.")
                if let configuration {
                    Text(configuration.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Button("Reveal Configuration in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([configuration])
                    }
                } else {
                    Text("Raio uses Ghostty’s defaults.")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Agent Panel", value: "⌘L")
                LabeledContent("Inline Ask", value: "⌘K")
                LabeledContent("Quick Open", value: "⌘P")
                Text("Raio takes precedence over Ghostty for these three shortcuts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Save Changes", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 560)
        .onAppear {
            settings = SettingsStore.load(from: Self.url)
            executable = settings.openCodeExecutable ?? ""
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

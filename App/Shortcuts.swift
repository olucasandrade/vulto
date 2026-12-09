import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

enum ShortcutScope: String, CaseIterable {
    case app = "Vulto"
    case palette = "Quick Open"
    case chat = "AI Chat"
    case model = "Model Picker"
    case terminal = "Terminal"
    case dialog = "Dialogs"
    case settings = "Settings"
}

struct ShortcutStroke: Codable, Equatable {
    static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    let key: String
    let flags: UInt
    var keyCode: UInt16? = nil

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16? = nil) {
        self.key = key
        flags = modifiers.rawValue
        self.keyCode = keyCode
    }

    init?(event: NSEvent) {
        let key = [36: "\r", 76: "\r", 53: "\u{1b}", 48: "\t", 51: "\u{8}", 49: " ",
                   123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}"][Int(event.keyCode)]
            ?? event.characters(byApplyingModifiers: [])?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        guard let key, key.count == 1, let scalar = key.unicodeScalars.first,
              scalar.value >= 32 || [8, 9, 13, 27].contains(scalar.value)
        else { return nil }
        self.init(key, event.modifierFlags.intersection(Self.modifiers), keyCode: event.keyCode)
    }

    var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }

    func matches(_ event: NSEvent) -> Bool {
        guard let input = Self(event: event) else { return false }
        return sameKeys(as: input)
    }

    func sameKeys(as other: Self) -> Bool { flags == other.flags && key == other.key }

    var label: String {
        let name: String
        switch key {
        case "\r": name = "↩"
        case "\u{1b}": name = "Esc"
        case "\t": name = "Tab"
        case "\u{8}": name = "⌫"
        case " ": name = "Space"
        case "\u{f700}": name = "↑"
        case "\u{f701}": name = "↓"
        case "\u{f702}": name = "←"
        case "\u{f703}": name = "→"
        default:
            if let scalar = key.unicodeScalars.first, (0xf704...0xf717).contains(scalar.value) {
                name = "F\(scalar.value - 0xf703)"
            } else {
                name = key.uppercased()
            }
        }
        return (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "") + name
    }

    var keyboardShortcut: KeyboardShortcut? {
        guard let character = key.first else { return nil }
        var modifiers: SwiftUI.EventModifiers = []
        if self.modifiers.contains(.control) { modifiers.insert(.control) }
        if self.modifiers.contains(.option) { modifiers.insert(.option) }
        if self.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if self.modifiers.contains(.command) { modifiers.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }

    var carbonModifiers: UInt32 {
        (modifiers.contains(.control) ? UInt32(controlKey) : 0)
            | (modifiers.contains(.option) ? UInt32(optionKey) : 0)
            | (modifiers.contains(.shift) ? UInt32(shiftKey) : 0)
            | (modifiers.contains(.command) ? UInt32(cmdKey) : 0)
    }
}

enum VultoShortcut: String, CaseIterable, Identifiable {
    case window, tab, closeTerminal, splitRight, splitDown, palette, folderSearch, quickTerminal, openActivity, settings
    case shrinkQuickTerminal, expandQuickTerminal
    case ask, agent, failedCommand, dismissFailure, terminalActions
    case switchSession, renameSession, sidebar, worktree, saveLayout, openLayout, previousSession, nextSession
    case home, root, commit, finder, copyBranch, hold, server, scripts, history, searchConversations, clipboardHistory, checkUpdates
    case clipboardCopy, clipboardDelete, clipboardClear
    case palettePrevious, paletteNext, paletteParent, paletteBrowse, paletteActivate, paletteInsert, paletteDismiss
    case paletteDirectories, paletteActions, paletteOpenCurrentFolder
    case send, stop, closeChat, modelPicker, chatWindow, yolo, retryChat, reviewChat, providerKey, deny, approve, attachReplySelection
    case modelSelect, modelDismiss, modelPrevious, modelNext
    case copyTerminal, pasteTerminal, acceptCompletion, acceptWord, dismissCompletion
    case cancelDialog, confirmDialog, allowDialog, retryCommit, attachSelection
    case closeSettings, saveSettings, generalPage, appearancePage, connectionsPage, shortcutsPage
    case addAgent, resetModels, configureEndpoint, useGhostty, applyAppearance, openGhostty, resetShortcuts
    case toggleActivity, toggleAutocomplete, toggleAICompletion, quickTop, quickBottom, quickLeft, quickRight, cancelRecording

    var id: String { rawValue }

    var scope: ShortcutScope {
        switch self {
        case .palettePrevious, .paletteNext, .paletteParent, .paletteBrowse, .paletteActivate, .paletteInsert,
             .paletteDismiss, .paletteDirectories, .paletteActions, .paletteOpenCurrentFolder,
             .clipboardCopy, .clipboardDelete, .clipboardClear: .palette
        case .send, .stop, .closeChat, .modelPicker, .chatWindow, .yolo, .retryChat, .reviewChat, .providerKey,
             .deny, .approve, .attachReplySelection: .chat
        case .modelSelect, .modelDismiss, .modelPrevious, .modelNext: .model
        case .copyTerminal, .pasteTerminal, .acceptCompletion, .acceptWord, .dismissCompletion: .terminal
        case .cancelDialog, .confirmDialog, .allowDialog, .retryCommit, .attachSelection: .dialog
        case .closeSettings, .saveSettings, .generalPage, .appearancePage, .connectionsPage, .shortcutsPage,
             .addAgent, .resetModels, .configureEndpoint, .useGhostty, .applyAppearance, .openGhostty, .resetShortcuts,
             .toggleActivity, .toggleAutocomplete, .toggleAICompletion, .quickTop, .quickBottom, .quickLeft,
             .quickRight, .cancelRecording: .settings
        default: .app
        }
    }

    var title: String { definition.0 }
    var defaults: [ShortcutStroke] { definition.1 }

    var ghosttyDefaultBinding: String? {
        switch self {
        case .window: "super+n"
        case .tab: "super+t"
        case .closeTerminal: "super+w"
        case .splitRight: "super+d"
        case .splitDown: "super+shift+d"
        case .copyTerminal: "super+c"
        case .pasteTerminal: "super+v"
        default: nil
        }
    }

    private var definition: (String, [ShortcutStroke]) {
        let command: NSEvent.ModifierFlags = .command
        let shifted: NSEvent.ModifierFlags = [.shift, .command]
        let option: NSEvent.ModifierFlags = [.option, .command]
        let control: NSEvent.ModifierFlags = [.control, .command]
        return switch self {
        case .switchSession: ("Switch Session", [.init("j", control)])
        case .renameSession: ("Rename Session", [.init("r", control)])
        case .sidebar: ("Toggle Session Sidebar", [.init("b", control)])
        case .worktree: ("New Worktree", [.init("w", control)])
        case .saveLayout: ("Save Layout", [.init("s", control)])
        case .openLayout: ("Open Layout", [.init("o", control)])
        case .previousSession: ("Previous Session", [.init("[", shifted)])
        case .nextSession: ("Next Session", [.init("]", shifted)])
        case .window: ("New Window", [.init("n", command)])
        case .tab: ("New Tab", [.init("t", command)])
        case .closeTerminal: ("Close Terminal Pane", [.init("w", command)])
        case .splitRight: ("Split Right", [.init("d", command)])
        case .splitDown: ("Split Down", [.init("d", shifted)])
        case .palette: ("Quick Open", [.init("p", command)])
        case .folderSearch: ("Find Folder", [.init("o", command)])
        case .quickTerminal: ("Toggle Quick Terminal", [.init("`", .control, keyCode: UInt16(kVK_ANSI_Grave))])
        case .shrinkQuickTerminal: ("Shrink Quick Terminal", [.init("-", option)])
        case .expandQuickTerminal: ("Expand Quick Terminal", [.init("=", option)])
        case .openActivity: ("Open Activity", [.init("j", option)])
        case .settings: ("Settings", [.init("s", command), .init(",", command)])
        case .ask: ("Ask AI", [.init("a", command), .init("k", command), .init("\r", command)])
        case .agent: ("Toggle Agent", [.init("l", command)])
        case .failedCommand: ("Ask Why It Failed", [.init("a", shifted), .init("\r", .control)])
        case .dismissFailure: ("Dismiss Failure Suggestion", [.init("a", option)])
        case .terminalActions: ("Show Terminal Actions", [.init("t", option)])
        case .home: ("Browse Home Folder", [.init("h", control)])
        case .root: ("Browse Macintosh", [.init("/", control)])
        case .commit: ("Draft Commit Message", [.init("m", shifted)])
        case .finder: ("Insert Finder Selection", [.init("i", shifted)])
        case .copyBranch: ("Copy Current Git Branch", [.init("b", shifted)])
        case .hold: ("Hold or Restore Command", [.init("h", shifted)])
        case .server: ("Open Local Server", [.init("u", shifted)])
        case .scripts: ("Discover Project Commands", [.init("r", shifted)])
        case .clipboardHistory: ("Clipboard History", [.init("v", shifted)])
        case .checkUpdates: ("Check for Updates", [.init("u", control)])
        case .clipboardCopy: ("Copy Clipboard History Entry", [.init("c", option)])
        case .clipboardDelete: ("Delete Clipboard History Entry", [.init("\u{8}", command)])
        case .clipboardClear: ("Clear Clipboard History", [.init("\u{8}", shifted)])
        case .history: ("Search Command History", [.init("r", command)])
        case .searchConversations: ("Search Agent Conversations", [.init("f", shifted)])
        case .palettePrevious: ("Previous Result", [.init("\u{f700}")])
        case .paletteNext: ("Next Result", [.init("\u{f701}")])
        case .paletteParent: ("Browse Parent Folder", [.init("\u{f702}")])
        case .paletteBrowse: ("Browse Selected Folder", [.init("\u{f703}"), .init("\u{f703}", .option)])
        case .paletteActivate: ("Activate Result", [.init("\r")])
        case .paletteInsert: ("Insert Selected Folder Path", [.init("\r", command), .init("\r", .option)])
        case .paletteDismiss: ("Go Back or Close Quick Open", [.init("\u{1b}")])
        case .paletteDirectories: ("Filter to Directories", [.init("1", command)])
        case .paletteActions: ("Filter to Actions", [.init("2", command)])
        case .paletteOpenCurrentFolder: ("Open Current Folder in Terminal", [.init("\r", .shift)])
        case .send: ("Send Message", [.init("\r", command)])
        case .stop: ("Stop Response", [.init(".", command)])
        case .closeChat: ("Minimize AI Chat", [.init("\u{1b}")])
        case .modelPicker: ("Choose Model", [.init("m", control)])
        case .chatWindow: ("Open Chat in a New Window", [.init("n", option)])
        case .yolo: ("Toggle YOLO Mode", [.init("y", option)])
        case .retryChat: ("Retry Connection", [.init("r", option)])
        case .reviewChat: ("Jump to Latest or Review Approval", [.init("j", command)])
        case .providerKey: ("Edit Chat Provider Key", [.init("k", option)])
        case .deny: ("Deny Pending Request", [.init("-", control)])
        case .approve: ("Approve Pending Request Once", [.init("=", control)])
        case .attachReplySelection: ("Attach Selected Reply Text", [.init("i", [.control, .option])])
        case .modelSelect: ("Select Model", [.init("\r")])
        case .modelDismiss: ("Close Model Picker", [.init("\u{1b}")])
        case .modelPrevious: ("Previous Model", [.init("\u{f700}")])
        case .modelNext: ("Next Model", [.init("\u{f701}")])
        case .copyTerminal: ("Copy Terminal Selection", [.init("c", command)])
        case .pasteTerminal: ("Paste into Terminal", [.init("v", command)])
        case .acceptCompletion: ("Accept Suggestion", [.init("\t"), .init("\u{f703}"), .init("f", .control)])
        case .acceptWord: ("Accept One Argument", [.init("\u{f703}", .option)])
        case .dismissCompletion: ("Dismiss Suggestion", [.init("\u{1b}")])
        case .cancelDialog: ("Close or Cancel Dialog", [.init("\u{1b}")])
        case .confirmDialog: ("Submit Dialog", [.init("\r")])
        case .allowDialog: ("Allow Terminal Confirmation", [.init("\r", shifted)])
        case .retryCommit: ("Retry Commit Draft", [.init("r", option)])
        case .attachSelection: ("Attach Terminal Selection", [.init("i", option)])
        case .closeSettings: ("Close Settings", [.init("\u{1b}")])
        case .saveSettings: ("Save Settings", [.init("\r")])
        case .generalPage: ("Show General", [.init("1", command)])
        case .appearancePage: ("Show Appearance", [.init("2", command)])
        case .connectionsPage: ("Show AI Connections", [.init("3", command)])
        case .shortcutsPage: ("Show Shortcuts", [.init("4", command)])
        case .addAgent: ("Add ACP Agent", [.init("a", control)])
        case .resetModels: ("Reset Saved Model Selections", [.init("m", option)])
        case .configureEndpoint: ("Configure Custom Endpoint", [.init("e", option)])
        case .useGhostty: ("Use Ghostty Configuration", [.init("g", option)])
        case .applyAppearance: ("Apply Appearance", [.init("\r", option)])
        case .openGhostty: ("Open Ghostty Configuration", [.init("o", option)])
        case .resetShortcuts: ("Restore Default Shortcuts", [.init("0", shifted)])
        case .toggleActivity: ("Toggle Command Activity", [.init("5", command)])
        case .toggleAutocomplete: ("Toggle Autocomplete", [.init("6", command)])
        case .toggleAICompletion: ("Toggle AI Autocomplete", [.init("7", command)])
        case .quickTop: ("Place Quick Terminal at Top", [.init("\u{f700}", control)])
        case .quickBottom: ("Place Quick Terminal at Bottom", [.init("\u{f701}", control)])
        case .quickLeft: ("Place Quick Terminal at Left", [.init("\u{f702}", control)])
        case .quickRight: ("Place Quick Terminal at Right", [.init("\u{f703}", control)])
        case .cancelRecording: ("Cancel Shortcut Recording", [.init(".", [.control, .command])])
        }
    }

}

@MainActor
@Observable
final class ShortcutSettings {
    static let shared = ShortcutSettings()
    private static let defaultsKey = "shortcutOverrides"
    private(set) var overrides: [String: [ShortcutStroke]]
    @ObservationIgnored private var recording: ((NSEvent) -> Void)?
    @ObservationIgnored private weak var recordingWindow: NSWindow?

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.defaultsKey)
        let saved = data.flatMap { try? JSONDecoder().decode([String: [ShortcutStroke]].self, from: $0) } ?? [:]
        overrides = saved.filter { !$0.value.isEmpty }
        guard !saved.isEmpty else { return }
        // A shortcut recorded before an upgrade can occupy a newly introduced default.
        for action in VultoShortcut.allCases where overrides[action.rawValue] == nil {
            let available = action.defaults.filter { !isAssigned($0, elsewhereThan: action) }
            guard available.count != action.defaults.count else { continue }
            if !available.isEmpty {
                overrides[action.rawValue] = available
            } else if let primary = action.defaults.first {
                let modifiers: [NSEvent.ModifierFlags] = [[.control, .option, .command], [.control, .shift, .command],
                                                          [.control, .option, .shift, .command]]
                let keys = [primary.key] + "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)
                let candidates = keys.lazy.flatMap { key in modifiers.map { ShortcutStroke(key, $0) } }
                if let replacement = candidates.first(where: { !self.isAssigned($0, elsewhereThan: action) }) {
                    overrides[action.rawValue] = [replacement]
                }
            }
        }
        if overrides != saved { save(overrides) }
    }

    private func isAssigned(_ stroke: ShortcutStroke, elsewhereThan action: VultoShortcut) -> Bool {
        conflict(for: stroke, excluding: action) != nil
    }

    private func conflict(for stroke: ShortcutStroke, excluding action: VultoShortcut) -> VultoShortcut? {
        VultoShortcut.allCases.first {
            $0 != action && conflicts(action, $0) && bindings($0).contains { $0.sameKeys(as: stroke) }
        }
    }

    func bindings(_ action: VultoShortcut) -> [ShortcutStroke] { overrides[action.rawValue] ?? action.defaults }
    func label(_ action: VultoShortcut, includingAlternates: Bool = true) -> String {
        let strokes = bindings(action)
        return includingAlternates ? strokes.map(\.label).joined(separator: " / ") : strokes.first?.label ?? ""
    }
    func matches(_ action: VultoShortcut, _ event: NSEvent) -> Bool {
        bindings(action).contains { $0.matches(event) }
    }

    func matching(in scope: ShortcutScope, _ event: NSEvent) -> VultoShortcut? {
        if scope == .app, event.modifierFlags.intersection([.control, .command, .option]).isEmpty { return nil }
        guard let stroke = ShortcutStroke(event: event) else { return nil }
        return VultoShortcut.allCases.first {
            $0.scope == scope && bindings($0).contains { $0.sameKeys(as: stroke) }
        }
    }

    func startRecording(_ handle: @escaping (NSEvent) -> Void) {
        recording = handle
        recordingWindow = NSApp.keyWindow
        QuickTerminalController.shared.unregisterHotKey()
    }

    func stopRecording() {
        recording = nil
        recordingWindow = nil
        QuickTerminalController.shared.registerHotKey()
    }

    func capture(_ event: NSEvent) -> Bool {
        guard let recording, let recordingWindow, (event.window ?? NSApp.keyWindow) === recordingWindow else { return false }
        if !event.isARepeat { recording(event) }
        return true
    }

    func set(_ strokes: [ShortcutStroke], for action: VultoShortcut) -> String? {
        guard !strokes.isEmpty else { return "Assign at least one shortcut." }
        for (index, stroke) in strokes.enumerated() {
            if strokes.prefix(index).contains(where: { $0.sameKeys(as: stroke) }) {
                return "This action already uses that shortcut."
            }
            if let conflict = conflict(for: stroke, excluding: action) {
                return "Already assigned to \(conflict.title)."
            }
        }
        if action == .quickTerminal, let stroke = strokes.first,
           !QuickTerminalController.shared.registerHotKey(stroke) {
            return "macOS could not register this global shortcut."
        }
        var updated = overrides
        let defaults = action.defaults
        let isDefault = action == .quickTerminal ? strokes == defaults : strokes.elementsEqual(defaults) { $0.sameKeys(as: $1) }
        updated[action.rawValue] = isDefault ? nil : strokes
        save(updated)
        return nil
    }

    func reset() -> String? {
        if let stroke = VultoShortcut.quickTerminal.defaults.first,
           !QuickTerminalController.shared.registerHotKey(stroke) {
            return "macOS could not register the default Quick Terminal shortcut."
        }
        save([:])
        return nil
    }

    private func conflicts(_ lhs: VultoShortcut, _ rhs: VultoShortcut) -> Bool {
        if lhs == .quickTerminal || rhs == .quickTerminal || lhs == .cancelRecording || rhs == .cancelRecording { return true }
        if lhs.scope == rhs.scope { return true }
        if lhs == .ask || rhs == .ask {
            return [.app, .terminal].contains(lhs == .ask ? rhs.scope : lhs.scope)
        }
        return lhs.scope == .app || rhs.scope == .app
    }

    private func save(_ updated: [String: [ShortcutStroke]]) {
        guard let data = try? JSONEncoder().encode(updated) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        overrides = updated
    }
}

private struct VultoShortcutsEnabled: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var vultoShortcutsEnabled: Bool {
        get { self[VultoShortcutsEnabled.self] }
        set { self[VultoShortcutsEnabled.self] = newValue }
    }
}

extension View {
    func vultoShortcut(_ action: VultoShortcut?, enabled: Bool = true) -> some View {
        modifier(VultoShortcutModifier(action: action, enabled: enabled))
    }
}

private struct VultoShortcutModifier: ViewModifier {
    let action: VultoShortcut?
    let enabled: Bool
    @State private var settings = ShortcutSettings.shared
    @Environment(\.vultoShortcutsEnabled) private var scopeEnabled

    func body(content: Content) -> some View {
        content.keyboardShortcut(enabled && scopeEnabled ? action.flatMap { settings.bindings($0).first?.keyboardShortcut } : nil)
    }
}

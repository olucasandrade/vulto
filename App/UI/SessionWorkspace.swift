import AppKit
import Observation
import SwiftUI
import VultoCore

indirect enum SavedPane: Codable, Hashable {
    case shell(directory: String, name: String, chat: Bool)
    case split(first: SavedPane, second: SavedPane, below: Bool, ratio: Double)

    var directories: [String] {
        switch self {
        case .shell(let directory, _, _): [directory]
        case .split(let first, let second, _, _): first.directories + second.directories
        }
    }
}

struct ProjectLayout: Codable {
    let name: String
    let tabs: [SavedPane]

    private static var file: URL {
        VultoPaths.applicationSupport(home: FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("layouts.json")
    }

    static func all() throws -> [Self] {
        do { return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    @MainActor
    func save() throws {
        var layouts = try Self.all()
        guard !layouts.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw SessionWorkspaceError("A layout already has this name.")
        }
        layouts.append(self)
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(layouts).write(to: Self.file, options: .atomic)
    }

    func checkDirectories() throws {
        for path in Set(tabs.flatMap(\.directories)) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw SessionWorkspaceError("This layout needs a missing directory: " + path)
            }
        }
    }
}

struct SessionWorkspaceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
@Observable
final class SessionList {
    static let shared = SessionList()

    private struct Entry {
        let id: UUID
        weak var session: WindowSession?
    }
    private var entries: [Entry] = []
    var focusedID: UUID?
    var attention: [UUID: ActivityState.Item] = [:]
    var sessions: [WindowSession] { entries.compactMap(\.session) }

    func register(_ session: WindowSession) {
        entries.removeAll { $0.session == nil || $0.id == session.id }
        entries.append(Entry(id: session.id, session: session))
    }

    func remove(_ session: WindowSession) {
        entries.removeAll { $0.session == nil || $0.id == session.id }
    }
}

enum WorkspacePrompt {
    case rename, worktree, saveLayout
    var title: String {
        switch self {
        case .rename: "Rename Session"
        case .worktree: "New Worktree"
        case .saveLayout: "Save Layout"
        }
    }
    var field: String {
        switch self {
        case .rename: "Session name"
        case .worktree: "New branch name"
        case .saveLayout: "Layout name"
        }
    }
}

struct WorkspacePromptView: View {
    let prompt: WorkspacePrompt
    let session: WindowSession
    @State private var value = ""
    @State private var message: String?
    @State private var busy = false
    @FocusState private var editing: Bool

    var body: some View {
        TextField(prompt.field, text: $value)
            .textFieldStyle(.roundedBorder)
            .focused($editing)
            .onSubmit { submit() }
            .onAppear {
                if prompt == .rename { value = session.displayName }
                editing = true
            }
        if prompt == .worktree { Text("Create a sibling checkout from the current commit and open it in a tab.") }
        if let message { Text(message).textSelection(.enabled) }
        Button(busy ? "Creating worktree…" : prompt.title) { submit() }
            .vultoShortcut(.confirmDialog)
            .disabled(busy || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func submit() {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !name.isEmpty else { return }
        message = nil
        do {
            switch prompt {
            case .rename:
                session.customName = name
            case .saveLayout:
                try session.saveProject(named: name)
            case .worktree:
                guard session.isWorkspaceSession else { throw SessionWorkspaceError("The terminal tab has closed.") }
                busy = true
                let cwd = session.workingDirectory
                let dialogID = session.dialogID
                let index = WindowSession.paletteIndex
                Task {
                    do {
                        let directory = try await Task.detached(priority: .userInitiated) {
                            try index.createWorktree(cwd: cwd, branch: name)
                        }.value
                        if session.dialogID == dialogID, session.hasDialog { session.dismissDialog(restoreFocus: false) }
                        session.openWorktree(directory)
                    } catch { message = error.localizedDescription }
                    busy = false
                }
                return
            }
            session.dismissDialog()
        } catch { message = error.localizedDescription }
    }
}

struct SessionSidebar: View {
    let appearance: TerminalAppearance
    let sessions: [WindowSession]
    let newSession: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sessions").fontWeight(.semibold).padding(10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sessions, id: \.id) { session in
                        Button { session.revealSession() } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.displayName).lineLimit(1)
                                Text(session.locationLabel).font(.caption).foregroundStyle(appearance.muted).lineLimit(1)
                                if let status = session.workspaceStatus {
                                    Text(status).font(.caption).foregroundStyle(appearance.accent)
                                }
                            }
                            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                            .background(SessionList.shared.focusedID == session.id ? appearance.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(session.workingDirectory)
                        .contextMenu {
                            Button("New Session") { session.newTab?() }
                            Button("Rename Session…") {
                                session.revealSession()
                                session.presentDialog(.workspace(.rename))
                            }
                        }
                    }
                }.padding(.horizontal, 4)
            }
        }
        .font(appearance.font).foregroundStyle(appearance.foreground)
        .frame(width: 195).frame(maxHeight: .infinity, alignment: .topLeading)
        .background(appearance.panel)
        .contentShape(Rectangle())
        .contextMenu { Button("New Session", action: newSession) }
    }
}

import RaioAgent
import RaioPalette
import SwiftUI

struct CommitDraftRequest: Identifiable {
    let id = UUID()
    let cwd: String
}

struct CommitDraftView: View {
    let request: CommitDraftRequest
    @Environment(WindowSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var subject = ""
    @State private var status = "Reading staged changes…"
    @State private var error: String?
    @State private var truncated = false
    @State private var ready = false
    @State private var confirmInsertion = false
    @State private var generationID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Commit Message").font(.headline)
            if truncated {
                Text("The staged diff was shortened to 20,000 characters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if ready {
                TextField("Commit subject", text: $subject)
                    .textFieldStyle(.roundedBorder)
            } else if error == nil {
                ProgressView(status).controlSize(.small)
            }
            if let error {
                Text(error).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if ready {
                    Button("Insert Commit Command") { confirmInsertion = true }
                        .keyboardShortcut(.defaultAction)
                        .disabled(subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else if error != nil {
                    Button("Try Again") { generationID = UUID() }
                }
            }
        }
        .frame(width: 440, alignment: .leading)
        .padding(20)
        .task(id: generationID) { await generate() }
        .confirmationDialog("Insert the commit command at the prompt?", isPresented: $confirmInsertion, titleVisibility: .visible) {
            Button("Insert") { insertCommand() }
        }
    }

    private func generate() async {
        error = nil
        ready = false
        truncated = false
        status = "Reading staged changes…"
        let index = WindowSession.paletteIndex
        let cwd = request.cwd
        do {
            let diff = try await Task.detached(priority: .userInitiated) { try index.stagedDiff(cwd: cwd) }.value
            try Task.checkCancellation()
            guard let prompt = CommitMessage.make(stagedDiff: diff, redactor: session.agent.promptRedactor()) else {
                error = "No staged changes. Stage the files you want to commit."
                return
            }
            truncated = prompt.truncated
            status = "Drafting a commit message…"
            let transient = !session.panelVisible && session.agent.connection == .idle
            defer {
                if transient, !session.panelVisible { session.agent.disconnect() }
            }
            let reply = try await session.agent.commitReply(for: prompt.text, cwd: cwd)
            guard let result = CommitMessage.subject(from: reply) else {
                error = "The model didn’t return a commit subject."
                return
            }
            subject = result
            ready = true
        } catch is CancellationError {
            return
        } catch let failure {
            error = session.agent.promptRedactor().redact(failure.localizedDescription)
        }
    }

    private func insertCommand() {
        let text = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let safe = CommitMessage.subject(from: text), safe == text,
              let terminal = session.terminal, terminal.isAtPrompt, terminal.isInputEmpty
        else {
            error = "Use a one-line subject and an empty zsh prompt."
            return
        }
        let current = URL(fileURLWithPath: terminal.workingDirectory).resolvingSymlinksInPath()
        let original = URL(fileURLWithPath: request.cwd).resolvingSymlinksInPath()
        guard current == original else {
            error = "The terminal directory changed. Reopen the draft there."
            return
        }
        guard terminal.sendText("git commit -m " + PaletteIndex.quote(safe)) else {
            error = "Could not insert into the terminal."
            return
        }
        dismiss()
        DispatchQueue.main.async { terminal.focus() }
    }
}

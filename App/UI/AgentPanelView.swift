import SwiftUI

struct AgentPanelView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent")
                .font(.headline)
            Text("No session yet. M1 starts a hidden `opencode acp` process and streams a free model here.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text("⌘L closes this panel")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct InlineAskView: View {
    @Environment(WindowSession.self) private var session
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask")
                .font(.headline)
            TextField("Ask about the terminal", text: $draft)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Close") {
                    session.inlineAskVisible = false
                }
                .keyboardShortcut(.cancelAction)
            }
            Text("M1 wires this to the same ACP session as the side panel, with explicit context only.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 460)
    }
}

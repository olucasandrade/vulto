import AppKit
import RaioCore
import SwiftUI

struct BlockOverlay: View {
    @Environment(WindowSession.self) private var session
    @State private var selected: CommandBlock.ID?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 5) {
                ForEach(session.blocks.blocks) { block in
                    Button {
                        selected = block.id
                    } label: {
                        Image(systemName: marker(block).symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(marker(block).color)
                            .frame(width: 20, height: 21)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(marker(block).title) · \(block.command)")
                    .accessibilityLabel("\(marker(block).title), \(block.command)")
                    .popover(isPresented: shown(block.id), arrowEdge: .trailing) {
                        details(block)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .frame(width: 25)
    }

    private func shown(_ id: CommandBlock.ID) -> Binding<Bool> {
        Binding(get: { selected == id }, set: { if !$0 { selected = nil } })
    }

    private func details(_ block: CommandBlock) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(block.command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text(marker(block).title).font(.caption).foregroundStyle(.secondary)
            if let result = block.result, !result.output.isEmpty {
                ScrollView {
                    Text(result.output)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190)
            }
            HStack(spacing: 12) {
                if let output = block.result?.output, !output.isEmpty {
                    Button("Copy Output") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(output, forType: .string)
                    }
                    Button("Attach to Agent") {
                        session.agent.attachOutput(output, command: block.command)
                        selected = nil
                        if !session.panelVisible { session.togglePanel() }
                    }
                }
                Button("Draft Commit Message") {
                    selected = nil
                    session.commitRequest = CommitDraftRequest(cwd: block.cwd)
                }
            }
        }
        .padding(14)
        .frame(width: 460, alignment: .leading)
    }

    private func marker(_ block: CommandBlock) -> (symbol: String, color: Color, title: String) {
        guard let result = block.result else { return ("circle.dotted", .secondary, "Running") }
        guard let status = result.exitStatus else { return ("circle", .secondary, "Finished") }
        if status == 0 { return ("checkmark.circle.fill", .green, "Succeeded") }
        return ("xmark.circle.fill", .red, "Exit \(status)")
    }
}

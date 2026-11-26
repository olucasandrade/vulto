import RaioPalette
import SwiftUI

struct PaletteView: View {
    @Environment(WindowSession.self) private var session

    private var items: [PaletteItem] {
        [
            PaletteItem(
                id: "action.panel",
                title: "Toggle agent panel",
                subtitle: "⌘L",
                kind: .action,
                payload: "panel"
            ),
            PaletteItem(
                id: "action.ask",
                title: "Inline ask",
                subtitle: "⌘K",
                kind: .action,
                payload: "ask"
            ),
        ]
    }

    private var results: [PaletteItem] {
        PaletteSearch(limit: 20).search(query: session.paletteQuery, items: items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Quick open", text: queryBinding)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
            ForEach(results) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            if results.isEmpty {
                Text("No matches. M3 adds files, directories, branches, and snippets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Close") {
                    session.paletteVisible = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 24)
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var queryBinding: Binding<String> {
        Binding(
            get: { session.paletteQuery },
            set: { session.paletteQuery = $0 }
        )
    }
}

import SwiftUI

struct TerminalActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, enabled: enabled, reduceMotion: reduceMotion)
    }

    private struct ActionLabel: View {
        let configuration: Configuration
        let enabled: Bool
        let reduceMotion: Bool
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            let fill = configuration.isPressed ? 0.20 : (hovered && enabled ? 0.13 : 0.07)
            configuration.label
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(.foreground.opacity(fill), in: shape)
                .overlay { shape.strokeBorder(.foreground.opacity(hovered && enabled ? 0.19 : 0.10)) }
                .contentShape(shape)
                .onHover { hovered = $0 }
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovered)
        }
    }
}

struct TerminalDialog<Content: View>: View {
    let appearance: TerminalAppearance
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.48).onTapGesture {}
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close")
                }
                Rectangle().fill(appearance.foreground.opacity(0.20)).frame(height: 1)
                content()
            }
            .padding(20)
            .frame(maxWidth: 455)
            .padding(.horizontal, 12)
            .background(appearance.background)
            .overlay { Rectangle().strokeBorder(appearance.foreground.opacity(0.25)) }
            .shadow(color: .black.opacity(0.35), radius: 20, y: 5)
            .accessibilityAddTraits(.isModal)
        }
        .font(appearance.font)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.foreground)
        .buttonStyle(TerminalActionStyle())
        .textFieldStyle(.plain)
        .onExitCommand(perform: close)
        .transition(.opacity)
    }
}

struct TerminalProgress: View {
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        Label {
            Text(label)
        } icon: {
            Image(systemName: "circle.dotted")
                .rotationEffect(.degrees(rotating ? 360 : 0))
                .onAppear {
                    if !reduceMotion {
                        withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { rotating = true }
                    }
                }
        }
    }
}

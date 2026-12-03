import AppKit
import SwiftUI

struct TerminalActionStyle: ButtonStyle {
    var quiet = false
    var filled = false
    var fillColor: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, enabled: enabled, reduceMotion: reduceMotion, quiet: quiet, filled: filled, fillColor: fillColor)
    }

    private struct ActionLabel: View {
        let configuration: Configuration
        let enabled: Bool
        let reduceMotion: Bool
        let quiet: Bool
        let filled: Bool
        let fillColor: Color?
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            let fill = if filled {
                configuration.isPressed ? 0.82 : (hovered ? 0.92 : 1.0)
            } else {
                configuration.isPressed ? 0.20 : (hovered && enabled ? 0.11 : (quiet ? 0 : 0.07))
            }
            configuration.label
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background {
                    if filled, let fillColor { shape.fill(fillColor.opacity(fill)) }
                    else { shape.fill(.foreground.opacity(fill)) }
                }
                .overlay {
                    if !quiet && !filled { shape.strokeBorder(.foreground.opacity(hovered && enabled ? 0.19 : 0.10)) }
                }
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
                        .accessibilityLabel("Close")
                }
                Rectangle().fill(appearance.rule).frame(height: 1)
                content()
            }
            .padding(20)
            .frame(maxWidth: 455)
            .padding(.horizontal, 12)
            .background(appearance.panel)
            .overlay { Rectangle().strokeBorder(appearance.rule) }
            .shadow(color: .black.opacity(0.35), radius: 20, y: 5)
            .accessibilityAddTraits(.isModal)
        }
        .font(appearance.font)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.foreground)
        .buttonStyle(TerminalActionStyle(quiet: true))
        .textFieldStyle(.plain)
        .background {
            WindowShortcutHandler(shortcut: .cancelDialog) { _ in
                close()
                return true
            }
            .frame(width: 0, height: 0)
        }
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

struct WindowShortcutHandler: NSViewRepresentable {
    @Environment(\.terminalTabSelected) private var tabSelected
    let shortcut: VultoShortcut
    let handle: (NSWindow) -> Bool

    func makeNSView(context: Context) -> Listener {
        let view = Listener(frame: .zero)
        view.tabSelected = tabSelected
        view.action = shortcut
        view.handle = handle
        return view
    }

    func updateNSView(_ nsView: Listener, context: Context) {
        nsView.tabSelected = tabSelected
        nsView.handle = handle
    }
    static func dismantleNSView(_ nsView: Listener, coordinator: ()) { nsView.removeMonitor() }

    final class Listener: NSView {
        var tabSelected = true
        var action = VultoShortcut.cancelDialog
        var handle: ((NSWindow) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, self.tabSelected, let window = self.window, (event.window ?? NSApp.keyWindow) === window, ShortcutSettings.shared.matches(self.action, event) else { return false }
                    guard !ShortcutSettings.shared.capture(event) else { return true }
                    return event.isARepeat || self.handle?(window) == true
                }
                return handled ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

import AppKit
import SwiftUI

struct TerminalResizeHandle: NSViewRepresentable {
    let vertical: Bool
    let length: CGFloat
    let appearance: TerminalAppearance
    let label: String
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView(frame: .zero) }

    func updateNSView(_ view: HandleView, context: Context) {
        view.vertical = vertical
        view.lineColor = NSColor(appearance.foreground)
        view.resize = resize
        view.setAccessibilityLabel(label)
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HandleView, context: Context) -> CGSize? {
        CGSize(width: vertical ? 9 : length, height: vertical ? length : 9)
    }

    final class HandleView: NSView {
        var vertical = false
        var lineColor = NSColor.textColor
        var resize: ((CGFloat) -> Void)?
        private var previous: CGPoint?

        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
        }

        override func draw(_ dirtyRect: NSRect) {
            lineColor.withAlphaComponent(previous == nil ? 0.16 : 0.38).setFill()
            let line = vertical
                ? CGRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
                : CGRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)
            line.fill()
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            previous = event.locationInWindow
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let previous else { return }
            let point = event.locationInWindow
            self.previous = point
            resize?(vertical ? point.x - previous.x : previous.y - point.y)
        }

        override func mouseUp(with event: NSEvent) {
            previous = nil
            needsDisplay = true
        }
    }
}

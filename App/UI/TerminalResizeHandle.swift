import AppKit
import SwiftUI

struct TerminalResizeHandle: NSViewRepresentable {
    let vertical: Bool
    let length: CGFloat
    let appearance: TerminalAppearance
    let label: String
    var showsDivider = true
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView(frame: .zero) }

    func updateNSView(_ view: HandleView, context: Context) {
        view.vertical = vertical
        view.lineColor = NSColor(appearance.foreground)
        view.showsDivider = showsDivider
        view.resize = resize
        view.setAccessibilityLabel(label)
        if showsDivider {
            view.setAccessibilityHelp(vertical ? "Use Left and Right Arrow to resize." : "Use Up and Down Arrow to resize.")
        }
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HandleView, context: Context) -> CGSize? {
        CGSize(width: vertical ? 9 : length, height: vertical ? length : 9)
    }

    final class HandleView: NSView {
        var vertical = false
        var lineColor = NSColor.textColor
        var showsDivider = true
        var resize: ((CGFloat) -> Void)?
        private var previous: CGPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override var acceptsFirstResponder: Bool { showsDivider }

        override func becomeFirstResponder() -> Bool {
            needsDisplay = true
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            needsDisplay = true
            return super.resignFirstResponder()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard showsDivider || previous != nil else { return }
            let focused = window?.firstResponder === self
            lineColor.withAlphaComponent(focused ? 0.75 : (previous == nil ? 0.16 : 0.38)).setFill()
            let line = vertical
                ? CGRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
                : CGRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)
            line.fill()
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection(ShortcutStroke.modifiers).isEmpty else {
                super.keyDown(with: event)
                return
            }
            switch (vertical, event.specialKey) {
            case (true, .leftArrow), (false, .upArrow): resize?(-16)
            case (true, .rightArrow), (false, .downArrow): resize?(16)
            default: super.keyDown(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            previous = window?.convertPoint(toScreen: event.locationInWindow)
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let previous, let window else { return }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            self.previous = point
            resize?(vertical ? point.x - previous.x : previous.y - point.y)
        }

        override func mouseUp(with event: NSEvent) {
            previous = nil
            needsDisplay = true
        }
    }
}

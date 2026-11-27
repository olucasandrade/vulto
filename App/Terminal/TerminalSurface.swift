import SwiftUI

struct TerminalAppearance: Equatable {
    var foreground = Color(nsColor: .textColor)
    var background = Color(nsColor: .textBackgroundColor)
    var fontName: String?
    var fontSize: CGFloat = 13

    var font: Font {
        if let fontName { return .custom(fontName, size: fontSize) }
        return .system(size: fontSize, design: .monospaced)
    }
}

/// The seam M0 fills with a real Ghostty surface. The placeholder implements
/// this so the window, shortcuts, and panel can compile before GhosttyKit exists.
@MainActor
protocol TerminalSurface: AnyObject {
    var workingDirectory: String { get }
    var isAtPrompt: Bool { get }
    var isInputEmpty: Bool { get }
    func acceptCompletion() -> Bool
    func focus()
    func send(_ text: String)
    func sendText(_ text: String) -> Bool
    func resize(columns: Int, rows: Int)
    func setFocused(_ focused: Bool)
}


extension TerminalSurface {
    func acceptCompletion() -> Bool { false }
}

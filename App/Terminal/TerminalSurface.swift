import Foundation

/// The seam M0 fills with a real Ghostty surface. The placeholder implements
/// this so the window, shortcuts, and panel can compile before GhosttyKit exists.
@MainActor
protocol TerminalSurface: AnyObject {
    var workingDirectory: String { get }
    var isAtPrompt: Bool { get }
    var isInputEmpty: Bool { get }
    func focus()
    func send(_ text: String)
    func sendText(_ text: String) -> Bool
    func resize(columns: Int, rows: Int)
    func setFocused(_ focused: Bool)
}

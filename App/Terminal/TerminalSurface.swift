import CoreText
import SwiftUI

struct TerminalAppearance: Equatable {
    private static let defaultFontName: String? = {
        // Ghostty embeds this face for its renderer. SwiftUI needs the bundled faces registered in this process.
        for style in ["Regular", "SemiBold", "Bold"] {
            if let url = Bundle.main.url(forResource: "JetBrainsMono-\(style)", withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        return NSFont(name: "JetBrainsMono-Regular", size: 13)?.fontName
    }()

    var foreground = Color(nsColor: .textColor)
    var background = Color(nsColor: .textBackgroundColor)
    var fontName = Self.defaultFontName
    var fontSize: CGFloat = 13
    var theme: TerminalTheme?

    var panel: Color { theme.map { TerminalTheme.color($0.colors.panel) } ?? background }
    var control: Color { theme.map { TerminalTheme.color($0.colors.control) } ?? foreground.opacity(0.07) }
    var rule: Color { theme.map { TerminalTheme.color($0.colors.line) } ?? foreground.opacity(0.15) }
    var muted: Color { theme.map { TerminalTheme.color($0.colors.muted) } ?? foreground.opacity(0.70) }
    var accent: Color { theme.map { TerminalTheme.color($0.colors.accent) } ?? foreground }
    var selection: Color { theme.map { TerminalTheme.color($0.colors.selection) } ?? foreground.opacity(0.14) }

    var font: Font { font(at: fontSize) }

    func font(at size: CGFloat) -> Font {
        if let fontName { return .custom(fontName, size: size) }
        return .system(size: size, design: .monospaced)
    }
}

/// The seam M0 fills with a real Ghostty surface. The placeholder implements
/// this so the window, shortcuts, and panel can compile before GhosttyKit exists.
@MainActor
protocol TerminalSurface: AnyObject {
    var workingDirectory: String { get }
    var workingDirectoryRevision: Int { get }
    var isAtPrompt: Bool { get }
    var isInputEmpty: Bool { get }
    var promptRevision: PromptRevision? { get }
    var hasHeldCommand: Bool { get }
    func editPrompt(_ action: PromptEdit, at revision: PromptRevision) async -> PromptEditResult
    func visibleText() -> String?
    func focus()
    func send(_ text: String)
    func sendText(_ text: String) -> Bool
    func insertCommand(_ command: String) -> Bool
    func resize(columns: Int, rows: Int)
    func setFocused(_ focused: Bool)
}

struct PromptRevision: Equatable {
    let generation: String
    let edit: Int
}

enum PromptEdit {
    case arguments(String)
    case hold(restore: Bool)
    case command(String)

    var frame: (action: String, payload: String) {
        switch self {
        case .arguments(let text): ("arguments", text)
        case .hold(let restore): (restore ? "restore" : "hold", "")
        case .command(let text): ("command", text)
        }
    }
}

enum PromptEditResult: String {
    case accepted, unavailable, stale, boundary, occupied, empty, held, invalid, oversized, timeout

    var message: String? {
        switch self {
        case .accepted: nil
        case .unavailable: "Wait for an interactive zsh prompt in insert mode."
        case .stale: "The terminal prompt changed. Try again from Quick Open."
        case .boundary: "Move the cursor between shell arguments, outside quotes or expansions."
        case .occupied: "Clear or hold the current command first."
        case .empty: "There is no command to hold or restore."
        case .held: "A command is already held. Clear the current line before restoring it."
        case .invalid: "This text cannot be inserted at the prompt."
        case .oversized: "This selection is too large to insert at once."
        case .timeout: "The shell did not confirm the edit. Check the terminal before retrying."
        }
    }
}

import AppKit

@MainActor
final class PlaceholderTerminalSurface: NSView, TerminalSurface {
    private let promptLabel = NSTextField(labelWithString: "~ %")
    private let noteLabel = NSTextField(wrappingLabelWithString: "")

    let workingDirectory: String = FileManager.default.currentDirectoryPath
    let workingDirectoryRevision = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        promptLabel.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        promptLabel.textColor = NSColor(calibratedRed: 0.55, green: 0.85, blue: 0.55, alpha: 1)
        promptLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        noteLabel.textColor = NSColor.secondaryLabelColor
        noteLabel.maximumNumberOfLines = 4
        noteLabel.stringValue = "Ghostty surface is not linked yet. M0 replaces this view with libghostty."
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(promptLabel)
        addSubview(noteLabel)
        NSLayoutConstraint.activate([
            promptLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            promptLabel.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            noteLabel.leadingAnchor.constraint(equalTo: promptLabel.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            noteLabel.topAnchor.constraint(equalTo: promptLabel.bottomAnchor, constant: 8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func focus() {
        window?.makeFirstResponder(self)
    }

    var isAtPrompt: Bool { false }
    var isInputEmpty: Bool { false }
    var promptRevision: PromptRevision? { nil }
    var hasHeldCommand: Bool { false }

    func editPrompt(_ action: PromptEdit, at revision: PromptRevision) async -> PromptEditResult { .unavailable }

    func visibleText() -> String? { nil }

    func send(_ text: String) {}

    func sendText(_ text: String) -> Bool { false }

    func insertCommand(_ command: String) -> Bool { false }

    func resize(columns: Int, rows: Int) {}

    func setFocused(_ focused: Bool) {}

    override var acceptsFirstResponder: Bool { true }
}

#if !VULTO_SKIP_GHOSTTY
import AppKit
import CoreText
import GhosttyKit
import QuartzCore
import VultoAgent
import VultoCore

@MainActor
final class GhosttyTerminalSurface: NSView, TerminalSurface, @MainActor NSTextInputClient {
    private(set) var surface: ghostty_surface_t?
    var initialDirectory: String?
    var onFocus: (() -> Void)?
    var onSplit: ((PaneDirection) -> Void)?
    var onClosePane: (() -> Bool)?
    var onTerminalActions: ((String?, CGPoint) -> Void)?
    var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path
    var openWindow: (() -> Void)?
    var openTab: (() -> Void)?
    var onWindowAttached: ((NSWindow) -> Void)?
    var onPrompt: ((String) -> Void)?
    var onScreenAtPrompt: ((String) -> Void)?
    var onCommandStart: ((String, String) -> Void)?
    var onCommandFinish: ((Int?, String) -> Void)?
    private var promptDetector: PromptDetector?
    private var blockFlush: Task<Void, Never>?
    private var pendingBlockEnd: Int?
    private let autocomplete = TerminalAutocomplete()
    private var terminalFocused = false
    private(set) var terminalAppearance = GhosttyRuntime.shared.appearance
    var onConfirmation: ((String, @escaping (Bool) -> Void) -> Void)?
    var onAppearance: ((TerminalAppearance) -> Void)?
    var nextCommandContext: ((String) -> (last: CommandBlock?, inGitRepository: Bool))? {
        get { autocomplete.nextCommandContext }
        set { autocomplete.nextCommandContext = newValue }
    }

    var modelCompletion: ((String, String) async -> String?)? {
        get { autocomplete.modelSuggestion }
        set { autocomplete.modelSuggestion = newValue }
    }
    var isAtPrompt: Bool { promptDetector?.isAtPrompt == true }
    var isInputEmpty: Bool { promptDetector?.isInputEmpty == true }

    private var marked = ""
    private var markedSelection = NSRange(location: NSNotFound, length: 0)
    private var keyText: String?
    private var pendingCompletionClick: (event: NSEvent, suggestion: TerminalAutocomplete.Suggestion)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else {
            destroySurface()
            return
        }
        onWindowAttached?(window)
        createSurface(scale: window.backingScaleFactor)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowFocusChanged(_:)), name: name, object: window
            )
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowFocusChanged(_:)), name: NSApplication.didBecomeActiveNotification, object: NSApp
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: window
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowScreenChanged(_:)), name: NSWindow.didChangeScreenNotification, object: window
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged(_:)), name: .vultoSettingsChanged, object: nil
        )
        updateGeometry()
        focus()
        updateFocus()
    }

    override func layout() {
        super.layout()
        updateGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateGeometry()
    }

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        setFocused(window?.isKeyWindow == true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        setFocused(false)
        return true
    }

    func focus() { window?.makeFirstResponder(self) }

    func setFocused(_ focused: Bool) {
        terminalFocused = focused
        if !focused { autocomplete.invalidate() }
        if let surface { ghostty_surface_set_focus(surface, focused) }
        if focused { refreshCompletion() }
    }

    private func acceptCompletion() -> Bool {
        guard terminalFocused, isAtPrompt, !hasMarkedText(), let promptDetector,
              let suggestion = autocomplete.matchingSuggestion(input: promptDetector.input, visibleSuffix: promptDetector.visibleSuffix)
        else { return false }
        if suggestion.replacesInput, !promptDetector.replaceInput(with: suggestion) { return false }
        autocomplete.invalidate()
        promptDetector.inputMayHaveChanged()
        if !suggestion.replacesInput { send(suggestion.suffix) }
        focus()
        return true
    }

    func publishAppearance(_ appearance: TerminalAppearance) {
        var appearance = appearance
        if let surface, let raw = ghostty_surface_quicklook_font(surface) {
            let font = Unmanaged<CTFont>.fromOpaque(raw).takeRetainedValue()
            appearance.fontName = CTFontCopyPostScriptName(font) as String
            appearance.fontSize = CTFontGetSize(font)
        }
        guard terminalAppearance != appearance else { return }
        terminalAppearance = appearance
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            onAppearance?(terminalAppearance)
        }
    }

    func send(_ text: String) {
        guard let surface, !text.isEmpty else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    func sendText(_ text: String) -> Bool {
        guard let surface, isAtPrompt, !text.isEmpty else { return false }
        autocomplete.invalidate()
        if text.hasSuffix("\n") {
            guard isInputEmpty else { return false }
            let command = String(text.dropLast())
            guard !command.isEmpty, !command.contains("\n"), !command.contains("\r") else { return false }
            promptDetector?.commandStarted()
            send(command)
            var enter = ghostty_input_key_s()
            enter.action = GHOSTTY_ACTION_PRESS
            enter.keycode = 36
            _ = ghostty_surface_key(surface, enter)
        } else if text.contains("\n") || text.contains("\r") {
            promptDetector?.inputMayHaveChanged()
            text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
        } else {
            promptDetector?.inputMayHaveChanged()
            send(text)
        }
        return true
    }

    func insertCommand(_ command: String) -> Bool {
        guard ReplyCommands.isInsertable(command), let promptDetector, promptDetector.insertCommand(command)
        else { return false }
        autocomplete.invalidate()
        promptDetector.inputMayHaveChanged()
        focus()
        return true
    }

    func resize(columns: Int, rows: Int) {
        guard let surface, columns > 0, rows > 0,
              let columns = UInt16(exactly: columns), let rows = UInt16(exactly: rows)
        else { return }
        let size = ghostty_surface_size(surface)
        let width = UInt64(columns) * UInt64(size.cell_width_px)
        let height = UInt64(rows) * UInt64(size.cell_height_px)
        ghostty_surface_set_size(surface, UInt32(clamping: width), UInt32(clamping: height))
    }

    func destroySurface() {
        guard let surface else { return }
        self.surface = nil
        blockFlush?.cancel()
        pendingBlockEnd = nil
        autocomplete.invalidate()
        ghostty_surface_free(surface)
        promptDetector?.stop()
        promptDetector = nil
        GhosttyRuntime.shared.surfaces.remove(self)
    }

    func requestWindowClose(confirm needsConfirmation: Bool, entireTab: Bool = false) {
        let close = { [weak self] in
            guard let self else { return }
            if entireTab || onClosePane?() != true { window?.close() }
        }
        if needsConfirmation {
            requestConfirmation("Close the terminal and stop its process?") { approved in
                if approved { close() }
            }
        } else {
            close()
        }
    }

    func requestConfirmation(_ title: String, completion: @escaping (Bool) -> Void) {
        if let onConfirmation { onConfirmation(title, completion) }
        else { completion(false) }
    }

    private func createSurface(scale: CGFloat) {
        guard surface == nil, let app = GhosttyRuntime.shared.app else { return }
        var config = ghostty_surface_config_new()
        let view = Unmanaged.passUnretained(self).toOpaque()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform.macos.nsview = view
        config.userdata = view
        config.scale_factor = scale
        config.context = initialDirectory == nil ? GHOSTTY_SURFACE_CONTEXT_WINDOW : GHOSTTY_SURFACE_CONTEXT_SPLIT
        func makeSurface() -> ghostty_surface_t? {
            guard let initialDirectory else { return ghostty_surface_new(app, &config) }
            workingDirectory = initialDirectory
            return initialDirectory.withCString {
                config.working_directory = $0
                return ghostty_surface_new(app, &config)
            }
        }
        if let detector = PromptDetector() {
            autocomplete.onChange = { [weak detector] suggestion in detector?.show(suggestion) }
            autocomplete.prepare()
            detector.onPrompt = { [weak self] cwd in
                guard let self else { return }
                workingDirectory = cwd
                autocomplete.promptStarted()
                onPrompt?(cwd)
                if let onScreenAtPrompt { onScreenAtPrompt(readScreen()) }
                refreshCompletion()
            }
            detector.onCommand = { [weak self] command in
                guard let self else { return }
                flushBlock()
                autocomplete.commandStarted()
                onCommandStart?(command, workingDirectory)
            }
            detector.onCommandEnd = { [weak self] in self?.commandFinished(status: $0) }
            detector.onCommands = { [weak self] in self?.autocomplete.shellCommands = $0 }
            detector.onInput = { [weak self] in self?.refreshCompletion() }
            promptDetector = detector
            surface = detector.withEnvironment { pairs, count in
                config.env_vars = pairs
                config.env_var_count = count
                return makeSurface()
            }
        } else {
            surface = makeSurface()
        }
        if surface != nil {
            GhosttyRuntime.shared.surfaces.add(self)
            publishAppearance(terminalAppearance)
        } else {
            promptDetector?.stop()
            promptDetector = nil
            VultoLog.error("Could not create terminal surface", category: "surface")
        }
    }

    private func updateGeometry() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        // The Metal layer is hosted by the view. AppKit does not update its scale when the window changes displays.
        if let layer, let backingScale = window?.backingScaleFactor, layer.contentsScale != backingScale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = backingScale
            CATransaction.commit()
        }
        let pixels = convertToBacking(bounds).size
        ghostty_surface_set_content_scale(surface, pixels.width / bounds.width, pixels.height / bounds.height)
        ghostty_surface_set_size(surface, UInt32(pixels.width.rounded()), UInt32(pixels.height.rounded()))
        if let display = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            ghostty_surface_set_display_id(surface, display.uint32Value)
        }
        publishAppearance(terminalAppearance)
    }

    private func commandFinished(status: Int) {
        pendingBlockEnd = status
        blockFlush?.cancel()
        blockFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            if !Task.isCancelled { self?.flushBlock() }
        }
    }

    private func flushBlock() {
        guard let end = pendingBlockEnd else { return }
        pendingBlockEnd = nil
        guard let onCommandFinish else { return }
        var screen = readScreen().trimmingCharacters(in: .newlines)
        if isAtPrompt, let lastLine = screen.lastIndex(of: "\n") {
            screen = String(screen[..<lastLine])
        }
        onCommandFinish(end, screen)
        refreshCompletion()
    }

    private func readScreen() -> String {
        guard let surface else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var value = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &value) else { return "" }
        defer { ghostty_surface_free_text(surface, &value) }
        return value.text.map { String(cString: $0) } ?? ""
    }

    private func refreshCompletion() {
        let input = terminalFocused && isAtPrompt && pendingBlockEnd == nil && !hasMarkedText()
            ? promptDetector?.input : nil
        autocomplete.update(input, cwd: workingDirectory)
    }

    private func updateFocus() {
        setFocused(window?.isKeyWindow == true && window?.firstResponder === self)
    }

    @objc private func windowFocusChanged(_ notification: Notification) {
        updateFocus()
        if notification.name != NSWindow.didResignKeyNotification {
            DispatchQueue.main.async { [weak self] in self?.updateFocus() }
        }
    }
    @objc private func windowScreenChanged(_ notification: Notification) { updateGeometry() }
    @objc private func settingsChanged(_ notification: Notification) {
        autocomplete.invalidate()
        autocomplete.prepare()
        refreshCompletion()
    }

    @objc private func windowWillClose(_ notification: Notification) { destroySurface() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self,
              let surface
        else { return false }
        var key = makeKey(event, action: GHOSTTY_ACTION_PRESS, translated: event.modifierFlags)
        var flags = ghostty_binding_flags_e(rawValue: 0)
        let isBinding = (event.characters ?? "").withCString {
            key.text = $0
            return ghostty_surface_key_is_binding(surface, key, &flags)
        }
        guard isBinding else { return false }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let surface else { return }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let accepts = modifiers.isEmpty && (event.keyCode == 48 || event.keyCode == 124)
            || modifiers == .control && (event.charactersIgnoringModifiers?.lowercased() == "f" || event.characters == "\u{06}")
        if accepts, acceptCompletion() { return }
        if event.keyCode == 53 { autocomplete.dismiss() }
        else { autocomplete.invalidate() }
        if event.keyCode == 36 || event.keyCode == 76 {
            promptDetector?.commandStarted()
        } else {
            promptDetector?.inputMayHaveChanged()
        }
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let adjusted = ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags))
        var translated = event.modifierFlags
        for (flag, value) in Self.primaryModifiers {
            if adjusted.rawValue & value.rawValue != 0 { translated.insert(flag) }
            else { translated.remove(flag) }
        }
        let translatedEvent = translated == event.modifierFlags ? event : (NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: translated,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: translated) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode
        ) ?? event)
        let wasComposing = hasMarkedText()
        keyText = ""
        interpretKeyEvents([translatedEvent])
        let committed = keyText ?? ""
        keyText = nil

        var key = makeKey(event, action: action, translated: translated)
        key.composing = wasComposing || hasMarkedText()
        if wasComposing, !committed.isEmpty {
            send(committed)
        } else if !hasMarkedText() {
            let candidate = committed.isEmpty ? translatedEvent.characters(byApplyingModifiers: translated.subtracting(.control)) : committed
            if let candidate, let first = candidate.unicodeScalars.first,
               first.value >= 32, first.value != 127, !(0xF700...0xF8FF).contains(first.value) {
                candidate.withCString {
                    key.text = $0
                    _ = ghostty_surface_key(surface, key)
                }
                return
            }
        }
        _ = ghostty_surface_key(surface, key)
    }

    override func keyUp(with event: NSEvent) {
        guard let surface else { return }
        _ = ghostty_surface_key(surface, makeKey(event, action: GHOSTTY_ACTION_RELEASE, translated: event.modifierFlags))
    }

    override func flagsChanged(with event: NSEvent) {
        let modifier: NSEvent.ModifierFlags
        switch event.keyCode {
        case 54, 55: modifier = .command
        case 56, 60: modifier = .shift
        case 57: modifier = .capsLock
        case 58, 61: modifier = .option
        case 59, 62: modifier = .control
        default: return
        }
        guard let surface else { return }
        let action = event.modifierFlags.contains(modifier) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, makeKey(event, action: action, translated: event.modifierFlags))
    }

    private func makeKey(
        _ event: NSEvent, action: ghostty_input_action_e, translated: NSEvent.ModifierFlags
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = Self.mods(event.modifierFlags)
        key.consumed_mods = Self.mods(translated.subtracting([.control, .command]))
        if event.type == .keyDown || event.type == .keyUp {
            key.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        }
        return key
    }

    private static let primaryModifiers: [(NSEvent.ModifierFlags, ghostty_input_mods_e)] = [
        (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL),
        (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER),
    ]

    private static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var value: UInt32 = 0
        for (flag, mask) in primaryModifiers where flags.contains(flag) { value |= mask.rawValue }
        if flags.contains(.capsLock) { value |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(rawValue: value)
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: marked.utf16.count) }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        markedSelection = selectedRange
        if hasMarkedText() { autocomplete.invalidate() }
        if let surface {
            marked.withCString { ghostty_surface_preedit(surface, $0, UInt(marked.utf8.count)) }
        }
    }

    func unmarkText() {
        marked = ""
        markedSelection = NSRange(location: NSNotFound, length: 0)
        if let surface { ghostty_surface_preedit(surface, nil, 0) }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = (string as? NSAttributedString)?.string ?? (string as? String) else { return }
        if hasMarkedText() { unmarkText() }
        if keyText != nil { keyText?.append(text) }
        else {
            autocomplete.invalidate()
            promptDetector?.inputMayHaveChanged()
            send(text)
        }
    }

    override func doCommand(by selector: Selector) {}

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        return window.convertToScreen(convert(NSRect(x: x, y: y, width: width, height: height), to: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for trackingArea in trackingAreas { removeTrackingArea(trackingArea) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) { mousePosition(event) }
    override func mouseEntered(with event: NSEvent) { mousePosition(event) }
    override func mouseExited(with event: NSEvent) {
        if let surface { ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(event.modifierFlags)) }
    }
    override func mouseDragged(with event: NSEvent) {
        if let click = pendingCompletionClick {
            pendingCompletionClick = nil
            mouseButton(click.event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
        }
        mousePosition(event)
    }
    override func rightMouseDragged(with event: NSEvent) { mousePosition(event) }
    override func otherMouseDragged(with event: NSEvent) { mousePosition(event) }
    override func mouseDown(with event: NSEvent) {
        focus()
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.clickCount == 1, modifiers.isEmpty, let suggestion = completion(at: event.locationInWindow) {
            pendingCompletionClick = (event, suggestion)
            return
        }
        mouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }

    override func mouseUp(with event: NSEvent) {
        if let click = pendingCompletionClick {
            pendingCompletionClick = nil
            if completion(at: event.locationInWindow) == click.suggestion, acceptCompletion() { return }
            mouseButton(click.event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
        }
        mouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT)
    }

    private func completion(at windowPoint: CGPoint) -> TerminalAutocomplete.Suggestion? {
        guard terminalFocused, !hasMarkedText(), let surface, !ghostty_surface_mouse_captured(surface),
              let detector = promptDetector, detector.isAtPrompt, let suggestion = autocomplete.suggestion,
              detector.input == suggestion.prefix, detector.visibleSuffix == suggestion.suffix
        else { return nil }

        let size = ghostty_surface_size(surface)
        let cell = convertFromBacking(CGSize(width: Int(size.cell_width_px), height: Int(size.cell_height_px)))
        guard cell.width > 0, cell.height > 0 else { return nil }

        func screenPoint(_ x: UInt32, _ y: UInt32, tag: ghostty_point_tag_e = GHOSTTY_POINT_VIEWPORT) -> ghostty_point_s {
            ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_EXACT, x: x, y: y)
        }

        let origin = screenPoint(0, 0)
        guard let grid = screenText(surface, from: origin, through: origin) else { return nil }
        var cursorX = 0.0, cursorBottom = 0.0, imeWidth = 0.0, imeHeight = 0.0
        ghostty_surface_ime_point(surface, &cursorX, &cursorBottom, &imeWidth, &imeHeight)

        // Ghostty reports the cursor cell's horizontal midpoint and bottom, but text positions use the baseline.
        let column = ((cursorX - grid.x) / cell.width - 0.5).rounded()
        let row = floor((cursorBottom - grid.baseline) / cell.height)
        let point = convert(windowPoint, from: nil)
        let hitColumn = floor((point.x - grid.x) / cell.width)
        let hitRow = row + floor((point.y - (cursorBottom - cell.height)) / cell.height)
        guard column >= 0, column < CGFloat(size.columns), row >= 0, row < CGFloat(size.rows),
              hitColumn >= 0, hitColumn < CGFloat(size.columns), hitRow >= row, hitRow < CGFloat(size.rows),
              hitRow != row || hitColumn >= column
        else { return nil }

        let start = screenPoint(UInt32(column), UInt32(row), tag: GHOSTTY_POINT_ACTIVE)
        let end = screenPoint(UInt32(hitColumn), UInt32(hitRow))
        let expectedStart = UInt32(row) * UInt32(size.columns) + UInt32(column)
        // Verify the actual rendered cells, including wraps and wide characters, before consuming a click.
        guard let rendered = screenText(surface, from: start, through: end), rendered.offset == expectedStart,
              !rendered.text.isEmpty, suggestion.suffix.hasPrefix(rendered.text),
              let clickedCell = screenText(surface, from: end, through: end), !clickedCell.text.isEmpty
        else { return nil }
        return suggestion
    }

    private func screenText(
        _ surface: ghostty_surface_t, from start: ghostty_point_s, through end: ghostty_point_s
    ) -> (text: String, x: CGFloat, baseline: CGFloat, offset: UInt32)? {
        var value = ghostty_text_s()
        let selection = ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false)
        guard ghostty_surface_read_text(surface, selection, &value) else { return nil }
        defer { ghostty_surface_free_text(surface, &value) }
        guard value.tl_px_x >= 0, value.tl_px_y >= 0, let text = value.text else { return nil }
        let bytes = UnsafeRawBufferPointer(start: text, count: Int(value.text_len))
        return (String(decoding: bytes, as: UTF8.self), CGFloat(value.tl_px_x), CGFloat(value.tl_px_y), value.offset_start)
    }
    override func rightMouseDown(with event: NSEvent) {
        if let surface, !ghostty_surface_mouse_captured(surface) {
            focus()
            onTerminalActions?(selectedText(), convert(event.locationInWindow, from: nil))
            return
        }
        mouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT)
    }

    override func rightMouseUp(with event: NSEvent) {
        if let surface, ghostty_surface_mouse_captured(surface) {
            mouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT)
        }
    }

    private func selectedText() -> String? {
        guard let surface else { return nil }
        var selection = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &selection) else { return nil }
        defer { ghostty_surface_free_text(surface, &selection) }
        guard let text = selection.text else { return nil }
        let bytes = UnsafeRawBufferPointer(start: text, count: Int(min(selection.text_len, 128_000)))
        return String(decoding: bytes, as: UTF8.self)
    }

    override func otherMouseDown(with event: NSEvent) { mouseButton(event, GHOSTTY_MOUSE_PRESS, otherButton(event)) }
    override func otherMouseUp(with event: NSEvent) { mouseButton(event, GHOSTTY_MOUSE_RELEASE, otherButton(event)) }

    override func scrollWheel(with event: NSEvent) {
        autocomplete.invalidate()
        guard let surface else { return }
        let precise = event.hasPreciseScrollingDeltas
        let factor = precise ? 2.0 : 1.0
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX * factor, event.scrollingDeltaY * factor, precise ? 1 : 0)
    }

    private func mousePosition(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, point.y, Self.mods(event.modifierFlags))
    }

    private func mouseButton(_ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        mousePosition(event)
        _ = ghostty_surface_mouse_button(surface, state, button, Self.mods(event.modifierFlags))
    }

    private func otherButton(_ event: NSEvent) -> ghostty_input_mouse_button_e {
        guard (2...10).contains(event.buttonNumber) else { return GHOSTTY_MOUSE_UNKNOWN }
        return ghostty_input_mouse_button_e(rawValue: UInt32(event.buttonNumber + 1))
    }
}
#endif

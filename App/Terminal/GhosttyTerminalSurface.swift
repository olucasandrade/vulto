#if !VULTO_SKIP_GHOSTTY
import AppKit
import CoreText
import GhosttyKit
import QuartzCore
import VultoAgent
import VultoCore
import VultoSecrets

@MainActor
final class GhosttyTerminalSurface: NSView, TerminalSurface, @MainActor NSTextInputClient {
    private(set) var surface: ghostty_surface_t?
    var focusOnAttach = true
    var initialDirectory: String?
    var initialCommand: String?
    var isRunningCommand: Bool { surface.map { !ghostty_surface_process_exited($0) } ?? false }
    var onFocus: (() -> Void)?
    var onSplit: ((PaneDirection) -> Void)?
    var onClosePane: (() -> Bool)?
    var onCloseTab: (() -> Bool)?
    var onTerminalActions: ((String?, CGPoint) -> Void)?
    var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path {
        didSet {
            if workingDirectory != oldValue { workingDirectoryRevision += 1 }
        }
    }
    private(set) var workingDirectoryRevision = 0
    var openWindow: (() -> Void)?
    var openTab: (() -> Void)?
    var onWindowAttached: ((NSWindow) -> Void)?
    var onPaneClosed: (() -> Void)?
    var onPrompt: ((String) -> Void)?
    var onScreenAtPrompt: ((String) -> Void)?
    var onCommandStart: ((String, String) -> Void)?
    var onCommandFinish: ((Int?, String) -> Void)?
    var activityPane: UUID?
    private var activityID: ActivityState.ID?
    private var foregroundAgent: ActivityState.TerminalAgent?
    private var terminalAgentActivity = TerminalAgentActivity()
    private var promptDetector: PromptDetector?
    private var blockFlush: Task<Void, Never>?
    private var pendingBlockEnd: (status: Int?, command: UUID)?
    private var blockCommandID: UUID?
    private let autocomplete = TerminalAutocomplete()
    private var terminalFocused = false
    private(set) var terminalAppearance = GhosttyRuntime.shared.appearance
    var onConfirmation: ((String, @escaping (Bool) -> Void) -> Void)?
    var onAppearance: ((TerminalAppearance) -> Void)?
    var lastCommand: ((String) -> CommandBlock?)? {
        get { autocomplete.lastCommand }
        set { autocomplete.lastCommand = newValue }
    }

    func observeCompletion(_ block: CommandBlock, redactor: SecretRedactor) {
        autocomplete.observe(block, redactor: redactor)
    }

    var modelCompletion: ((String, String) async -> String?)? {
        get { autocomplete.modelSuggestion }
        set { autocomplete.modelSuggestion = newValue }
    }
    var isAtPrompt: Bool { promptDetector?.isAtPrompt == true }
    var isInputEmpty: Bool { promptDetector?.isInputEmpty == true }
    var promptRevision: PromptRevision? { hasMarkedText() ? nil : promptDetector?.promptRevision }
    var hasHeldCommand: Bool { promptDetector?.hasHeldCommand == true }

    func editPrompt(_ action: PromptEdit, at revision: PromptRevision) async -> PromptEditResult {
        guard !hasMarkedText(), let promptDetector else { return .unavailable }
        return await promptDetector.editPrompt(action, at: revision)
    }

    func visibleText() -> String? { surface == nil ? nil : readScreen(viewport: true) }

    private var marked = ""
    private var markedSelection = NSRange(location: NSNotFound, length: 0)
    private var keyText: String?
    private var pendingPromptClick: NSEvent?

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
        if focusOnAttach { focus() }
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
        pendingPromptClick = nil
        blockFlush?.cancel()
        pendingBlockEnd = nil
        blockCommandID = nil
        shellIntegrationEnded()
        autocomplete.close()
        ghostty_surface_free(surface)
        promptDetector?.stop()
        promptDetector = nil
        GhosttyRuntime.shared.surfaces.remove(self)
    }

    func requestWindowClose(confirm needsConfirmation: Bool, entireTab: Bool = false, entireWindow: Bool = false) {
        let close = { [weak self] in
            guard let self else { return }
            if !entireWindow, (entireTab ? onCloseTab : onClosePane)?() == true { return }
            window?.close()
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
            func create() -> ghostty_surface_t? {
                guard let initialCommand else { return ghostty_surface_new(app, &config) }
                return initialCommand.withCString {
                    config.command = $0
                    return ghostty_surface_new(app, &config)
                }
            }
            guard let initialDirectory else { return create() }
            workingDirectory = initialDirectory
            return initialDirectory.withCString {
                config.working_directory = $0
                return create()
            }
        }
        if let detector = PromptDetector() {
            autocomplete.onChange = { [weak detector] suggestion in detector?.show(suggestion) }
            autocomplete.traceSpan = { [weak detector] in detector?.traceSpan }
            autocomplete.prepare()
            detector.onPrompt = { [weak self] cwd in
                guard let self else { return }
                workingDirectory = cwd
                autocomplete.promptStarted(cwd: cwd)
                onPrompt?(cwd)
                if let onScreenAtPrompt { onScreenAtPrompt(readScreen()) }
                refreshCompletion()
            }
            detector.onCommand = { [weak self] command in
                guard let self else { return }
                flushBlock()
                blockCommandID = UUID()
                if let activityPane, let blockCommandID {
                    let id = ActivityState.ID(pane: activityPane, source: .terminal, run: blockCommandID)
                    activityID = id
                    foregroundAgent = .init(command: command)
                    ActivityIndicatorController.shared.apply(.start(id, terminalAgent: foregroundAgent))
                }
                autocomplete.commandStarted()
                onCommandStart?(command, workingDirectory)
            }
            detector.onCommandEnd = { [weak self] in self?.commandFinished(status: $0) }
            detector.onActivityRequest = { [weak self] token, waiting in
                guard let id = self?.activityID else { return }
                let event: ActivityState.Event = waiting
                    ? .request(id, token: token.uuidString, .reply)
                    : .resolve(id, token: token.uuidString)
                ActivityIndicatorController.shared.apply(event)
            }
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

    func reportTerminalProgress(_ state: ghostty_action_progress_report_state_e) {
        switch state {
        case GHOSTTY_PROGRESS_STATE_SET, GHOSTTY_PROGRESS_STATE_INDETERMINATE:
            reportTerminalAgent(.working)
        case GHOSTTY_PROGRESS_STATE_REMOVE:
            reportTerminalAgent(.clearProgress)
        case GHOSTTY_PROGRESS_STATE_ERROR:
            reportTerminalAgent(.failed)
        default:
            break
        }
    }

    func reportTerminalNotification(_ value: ghostty_action_desktop_notification_s) {
        guard foregroundAgent == .kimi else { return }
        if let signal = [value.title, value.body].compactMap({ pointer in
            pointer.flatMap { TerminalAgentActivity.Signal(kimiNotification: String(cString: $0)) }
        }).first {
            reportTerminalAgent(signal)
        }
    }

    private func reportTerminalAgent(_ signal: TerminalAgentActivity.Signal) {
        guard let activityPane, foregroundAgent == .kimi else { return }
        for event in terminalAgentActivity.receive(signal, pane: activityPane, agent: .kimi) {
            ActivityIndicatorController.shared.apply(event)
        }
    }

    private func clearTerminalAgent() {
        for event in terminalAgentActivity.close() {
            ActivityIndicatorController.shared.apply(event)
        }
        foregroundAgent = nil
    }

    func shellIntegrationEnded() {
        clearTerminalAgent()
        if let activityID {
            ActivityIndicatorController.shared.apply(.remove(activityID))
            self.activityID = nil
        }
    }

    private func commandFinished(status: Int?) {
        clearTerminalAgent()
        if let activityID {
            ActivityIndicatorController.shared.apply(.finish(activityID, ActivityState.Outcome(shellStatus: status)))
            self.activityID = nil
        }
        guard let blockCommandID else { return }
        pendingBlockEnd = (status, blockCommandID)
        blockFlush?.cancel()
        blockFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            if !Task.isCancelled { self?.flushBlock() }
        }
    }

    private func flushBlock() {
        guard let end = pendingBlockEnd else { return }
        pendingBlockEnd = nil
        guard end.command == blockCommandID else { return }
        blockCommandID = nil
        guard let onCommandFinish else { return }
        var screen = readScreen().trimmingCharacters(in: .newlines)
        if isAtPrompt, let lastLine = screen.lastIndex(of: "\n") {
            screen = String(screen[..<lastLine])
        }
        onCommandFinish(end.status, screen)
        refreshCompletion()
    }

    private func readScreen(viewport: Bool = false) -> String {
        guard let surface else { return "" }
        let tag = viewport ? GHOSTTY_POINT_VIEWPORT : GHOSTTY_POINT_SCREEN
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var value = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &value) else { return "" }
        defer { ghostty_surface_free_text(surface, &value) }
        return value.text.map { String(cString: $0) } ?? ""
    }

    private func refreshCompletion() {
        let input = terminalFocused && isAtPrompt && pendingBlockEnd == nil && !hasMarkedText()
            ? promptDetector?.autocompleteInput : nil
        autocomplete.update(input, cwd: workingDirectory, ownedSuffix: promptDetector?.visibleSuffix)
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

    @objc private func windowWillClose(_ notification: Notification) {
        onPaneClosed?()
        destroySurface()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return false }
        guard let surface, hasKeyBinding(event, surface: surface) else { return false }
        sendKeyDown(event, to: surface)
        return true
    }

    func hasConfiguredKeyBinding(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return hasKeyBinding(event, surface: surface)
    }

    private func hasKeyBinding(_ event: NSEvent, surface: ghostty_surface_t) -> Bool {
        var key = makeKey(event, action: GHOSTTY_ACTION_PRESS, translated: event.modifierFlags)
        var flags = ghostty_binding_flags_e(rawValue: 0)
        return (event.characters ?? "").withCString {
            key.text = $0
            return ghostty_surface_key_is_binding(surface, key, &flags)
        }
    }

    func requestShortcutClose() {
        guard let surface else { return }
        requestWindowClose(confirm: ghostty_surface_needs_confirm_quit(surface))
    }

    override func keyDown(with event: NSEvent) {
        guard let surface else { return }
        sendKeyDown(event, to: surface)
    }

    @IBAction func copy(_ sender: Any?) {
        performClipboardAction("copy_to_clipboard")
    }

    @IBAction func paste(_ sender: Any?) {
        autocomplete.invalidate()
        promptDetector?.inputMayHaveChanged()
        performClipboardAction("paste_from_clipboard")
    }

    private func performClipboardAction(_ action: String) {
        guard let surface else { return }
        _ = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }

    func handleClipboardShortcut(_ event: NSEvent) -> Bool {
        let shortcuts = ShortcutSettings.shared
        switch shortcuts.matching(in: .terminal, event) {
        case .copyTerminal:
            if !event.isARepeat { copy(nil) }
        case .pasteTerminal:
            if !event.isARepeat { paste(nil) }
        default:
            // AppKit's standard Edit shortcuts still apply to text fields outside the terminal.
            let defaults = VultoShortcut.copyTerminal.defaults + VultoShortcut.pasteTerminal.defaults
            return defaults.contains { $0.matches(event) } && !hasConfiguredKeyBinding(event)
        }
        return true
    }

    func handleCompletionShortcut(_ event: NSEvent) -> Bool {
        let shortcuts = ShortcutSettings.shared
        guard let action = shortcuts.matching(in: .terminal, event), let surface,
              !hasMarkedText(), !hasKeyBinding(event, surface: surface)
        else { return false }
        if action == .dismissCompletion {
            let hadSuggestion = autocomplete.suggestion != nil
            if !event.isARepeat { autocomplete.dismiss() }
            // Keep Escape available to ZLE when it is also the user's dismiss key.
            return hadSuggestion && event.keyCode != 53
        }
        guard let promptDetector else { return false }
        if action == .acceptCompletion {
            return promptDetector.acceptSuggestion(word: false)
        }
        if action == .acceptWord {
            return promptDetector.acceptSuggestion(word: true)
        }
        return false
    }

    private func sendKeyDown(_ event: NSEvent, to surface: ghostty_surface_t) {
        autocomplete.cancelWork()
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
        forwardPendingMouseDown()
        mousePosition(event)
    }
    override func rightMouseDragged(with event: NSEvent) { mousePosition(event) }
    override func otherMouseDragged(with event: NSEvent) { mousePosition(event) }

    override func mouseDown(with event: NSEvent) {
        focus()
        forwardPendingMouseDown()
        if safePromptClickLocation(for: event) != nil {
            pendingPromptClick = event
            return
        }
        mouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }

    override func mouseUp(with event: NSEvent) {
        if let down = pendingPromptClick, let caret = safePromptClickLocation(for: event) {
            pendingPromptClick = nil
            // Ghostty can emit Right Arrow for cells beyond the zsh buffer, where an autosuggestion widget accepts it.
            mouseButton(down, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, at: caret)
            mouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, at: caret)
            mousePosition(event)
            return
        }
        forwardPendingMouseDown()
        mouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT)
    }

    private func forwardPendingMouseDown() {
        guard let down = pendingPromptClick else { return }
        pendingPromptClick = nil
        mouseButton(down, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }

    private func safePromptClickLocation(for event: NSEvent) -> CGPoint? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty, let surface, !ghostty_surface_mouse_captured(surface),
              let trailing = promptDetector?.inputAfterCursor, !hasMarkedText()
        else { return nil }

        var x = 0.0, bottom = 0.0, preeditWidth = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &bottom, &preeditWidth, &height)
        let size = ghostty_surface_size(surface)
        let width = convertFromBacking(CGSize(width: Int(size.cell_width_px), height: 1)).width
        guard width > 0, height > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= bottom || (point.y >= bottom - height && point.x >= x + width / 2) else { return nil }

        // The IME position uses the live screen. Compare it with the viewport before adjusting a click in scrollback.
        let origin = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: 0)
        guard let grid = viewportText(surface, from: origin, through: origin) else { return nil }
        let column = ((x - grid.x) / width - 0.5).rounded()
        let row = floor((bottom - grid.baseline) / height)
        guard column >= 0, column < CGFloat(size.columns), row >= 0, row < CGFloat(size.rows) else { return nil }
        let active = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_EXACT,
                                     x: UInt32(column), y: UInt32(row))
        let caretOffset = UInt32(row) * UInt32(size.columns) + UInt32(column)
        guard let cell = viewportText(surface, from: active, through: active), cell.offset == caretOffset
        else { return nil }

        if !trailing.isEmpty {
            let hitColumn = min(max(0, floor((point.x - grid.x) / width)), CGFloat(size.columns) - 1)
            let hitRow = min(row + floor((point.y - (bottom - height)) / height), CGFloat(size.rows) - 1)
            let hit = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                      x: UInt32(hitColumn), y: UInt32(hitRow))
            guard let segment = viewportText(surface, from: active, through: hit), segment.offset == caretOffset,
                  segment.text.hasPrefix(trailing), segment.text != trailing
            else { return nil }
        }
        return CGPoint(x: x, y: bottom - height / 2)
    }

    private func viewportText(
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
            showTerminalActions(at: convert(event.locationInWindow, from: nil))
            return
        }
        mouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT)
    }

    func showTerminalActions(at point: CGPoint) {
        focus()
        onTerminalActions?(selectedText(), point)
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

    private func mousePosition(_ event: NSEvent, at point: CGPoint? = nil) {
        guard let surface else { return }
        let point = point ?? convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, point.y, Self.mods(event.modifierFlags))
    }

    private func mouseButton(
        _ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, at point: CGPoint? = nil
    ) {
        guard let surface else { return }
        mousePosition(event, at: point)
        _ = ghostty_surface_mouse_button(surface, state, button, Self.mods(event.modifierFlags))
    }

    private func otherButton(_ event: NSEvent) -> ghostty_input_mouse_button_e {
        guard (2...10).contains(event.buttonNumber) else { return GHOSTTY_MOUSE_UNKNOWN }
        return ghostty_input_mouse_button_e(rawValue: UInt32(event.buttonNumber + 1))
    }
}
#endif

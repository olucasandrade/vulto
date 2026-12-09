import AppKit
import VultoCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var shortcutMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        QuickTerminalController.shared.registerHotKey()
        ActivityIndicatorController.shared.start()
        ClipboardHistory.shared.start()
        ReleaseUpdates.shared.start()
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { Self.handleShortcut(event) }
            return handled ? nil : event
        }
        VultoLog.info("Vulto \(Vulto.version) launched", category: "app")
    }

    @MainActor
    private static func handleShortcut(_ event: NSEvent) -> Bool {
        let shortcuts = ShortcutSettings.shared
        if shortcuts.capture(event) { return true }
        let window = event.window ?? NSApp.keyWindow
        let session = WindowSession.forWindow(window)
        let chatOnly = window != nil && session?.chatWindow === window

        if let session, (session.dialog != nil && session.dialogInChatWindow == chatOnly)
            || (!chatOnly && session.commitRequest != nil) {
            if case .terminalActions(let selection, _) = session.dialog {
                if shortcuts.matches(.cancelDialog, event) || shortcuts.matches(.terminalActions, event) {
                    if !event.isARepeat { session.dismissDialog() }
                    return true
                }
                if let selection, shortcuts.matches(.attachSelection, event) {
                    if !event.isARepeat {
                        session.dismissDialog(restoreFocus: false)
                        if session.agent.attachSelection(selection, title: "Terminal selection") { session.openAgent() }
                    }
                    return true
                }
                if let shortcut = shortcuts.matching(in: .app, event),
                   [.window, .tab, .splitRight, .splitDown].contains(shortcut) {
                    if !event.isARepeat {
                        session.dismissDialog(restoreFocus: false)
                        shortcut.perform(in: session)
                    }
                    return true
                }
            }
            return false
        }
        if let session, !chatOnly, session.paletteVisible {
            if let handle = session.paletteKeyDown {
                if handle(event) { return true }
            } else if shortcuts.matches(.paletteDismiss, event) {
                if !event.isARepeat { session.closePalette() }
                return true
            }
        }
        if let session, chatOnly || session.panelVisible, session.modelPickerVisible, shortcuts.matches(.modelDismiss, event) {
            if !event.isARepeat {
                session.modelPickerVisible = false
                session.agentFocus += 1
            }
            return true
        }

        let terminalFocused = window?.firstResponder === (session?.terminal as? NSView) && session?.terminal != nil
        if let shortcut = shortcuts.matching(in: .app, event) {
            switch shortcut {
            case .quickTerminal:
                if !event.isARepeat { QuickTerminalController.shared.toggle() }
                return true
            case .openActivity:
                if !event.isARepeat { ActivityIndicatorController.shared.openFromMenu() }
                return true
            case .checkUpdates:
                if !event.isARepeat { ReleaseUpdates.shared.activate() }
                return true
            case .settings:
                guard let open = session?.openSettings ?? QuickTerminalController.shared.openSettings else { return false }
                if !event.isARepeat { open() }
                return true
            default: break
            }
            if chatOnly {
                if shortcut == .closeTerminal {
                    if !event.isARepeat { window?.performClose(nil) }
                    return true
                }
                return false
            }
            guard let session, shortcut.available(in: session) else { return false }
            let available = switch shortcut {
            case .ask, .terminalActions: terminalFocused && !session.paletteVisible && !session.modelPickerVisible
            case .failedCommand: session.latestFailure != nil && !session.paletteVisible
            case .dismissFailure: session.failedCommand != nil && !session.paletteVisible
            default: true
            }
            if available {
                #if !VULTO_SKIP_GHOSTTY
                if terminalFocused, shortcut.ghosttyDefaultBinding != nil, shortcuts.overrides[shortcut.rawValue] == nil,
                   let terminal = session.terminal as? GhosttyTerminalSurface, terminal.hasConfiguredKeyBinding(event) {
                    terminal.keyDown(with: event)
                    return true
                }
                #endif
                if session.paletteVisible && [.splitRight, .splitDown].contains(shortcut) { return true }
                if !event.isARepeat { shortcut.perform(in: session) }
                return true
            }
        }
        if let session, chatOnly || session.panelVisible, chatOnly || !session.paletteVisible, !session.modelPickerVisible {
            if shortcuts.matches(.chatWindow, event) {
                if !event.isARepeat { VultoShortcut.chatWindow.perform(in: session) }
                return true
            }
            if !terminalFocused, shortcuts.matches(.closeChat, event) {
                if !event.isARepeat { VultoShortcut.closeChat.perform(in: session) }
                return true
            }
        }

        if let session, chatOnly || session.panelVisible, !terminalFocused, chatOnly || !session.paletteVisible,
           !session.modelPickerVisible, let request = session.agent.permissions.first {
            if shortcuts.matches(.deny, event) {
                if !event.isARepeat { session.agent.deny(request) }
                return true
            }
            if shortcuts.matches(.approve, event), AgentSession.approvalOption(for: request) != nil {
                if !event.isARepeat { session.agent.approve(request) }
                return true
            }
        }

        #if !VULTO_SKIP_GHOSTTY
        if terminalFocused, session?.paletteVisible == false, session?.modelPickerVisible == false,
           let terminal = session?.terminal as? GhosttyTerminalSurface,
           terminal.handleClipboardShortcut(event) || terminal.handleCompletionShortcut(event) { return true }
        #endif

        // AppKit's Close menu still serves Settings and other native windows.
        if let session, VultoShortcut.closeTerminal.defaults.contains(where: { $0.matches(event) }),
           !shortcuts.matches(.closeTerminal, event) {
            if terminalFocused { (session.terminal as? NSView)?.keyDown(with: event) }
            return true
        }
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        let quickTerminal = QuickTerminalController.shared
        guard quickTerminal.window?.isVisible == true else { return true }

        let visibleWindows = sender.orderedWindows.filter { window in
            window.isVisible && window.styleMask.contains(.titled) && window.sheetParent == nil
                && (window.tabGroup?.selectedWindow ?? window) === window
        }
        let minimizedWindows = sender.windows.filter { $0.isMiniaturized && $0.styleMask.contains(.titled) }
        for window in minimizedWindows { window.deminiaturize(nil) }
        for window in visibleWindows.reversed() { window.orderFront(nil) }

        if let front = visibleWindows.first ?? minimizedWindows.first {
            front.makeKeyAndOrderFront(nil)
        } else if let openTerminal = quickTerminal.openTerminal {
            openTerminal()
        } else {
            return true
        }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        QuickTerminalController.shared.registerHotKey()
        #if !VULTO_SKIP_GHOSTTY
        GhosttyRuntime.shared.setActive(true)
        #endif
    }

    #if !VULTO_SKIP_GHOSTTY
    func applicationDidResignActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(false)
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        ActivityIndicatorController.shared.stop()
        QuickTerminalController.shared.unregisterHotKey()
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        #if !VULTO_SKIP_GHOSTTY
        GhosttyRuntime.shared.shutdown()
        #endif
    }
}

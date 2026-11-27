import AppKit
import VultoCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var shortcutMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        QuickTerminalController.shared.registerHotKey()
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard let session = WindowSession.forWindow(event.window ?? NSApp.keyWindow) else { return false }
                if event.keyCode == 53 {
                    if session.commitRequest != nil {
                        session.commitRequest = nil
                        session.terminal?.focus()
                        return true
                    }
                    if session.dialog != nil {
                        session.dismissDialog()
                        return true
                    }
                    if session.paletteVisible {
                        session.closePalette()
                        return true
                    }
                    if session.modelPickerVisible {
                        session.modelPickerVisible = false
                        session.agentFocus += 1
                        return true
                    }
                }
                if session.paletteVisible, !session.hasDialog, session.paletteKeyDown?(event) == true { return true }
                guard let shortcut = VultoShortcut(event: event), !session.hasDialog else { return false }
                if shortcut == .failedCommand {
                    guard session.latestFailure != nil, !session.paletteVisible else { return false }
                }
                if shortcut == .agentMode {
                    guard !session.paletteVisible, (event.window ?? NSApp.keyWindow)?.firstResponder === (session.terminal as? NSView)
                    else { return false }
                }
                if session.paletteVisible && (shortcut == .splitRight || shortcut == .splitDown) { return false }
                if !event.isARepeat { shortcut.perform(in: session) }
                return true
            }
            return handled ? nil : event
        }
        VultoLog.info("Vulto \(Vulto.version) launched", category: "app")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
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
        QuickTerminalController.shared.unregisterHotKey()
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        #if !VULTO_SKIP_GHOSTTY
        GhosttyRuntime.shared.shutdown()
        #endif
    }
}

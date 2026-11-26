import AppKit
import RaioCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var shortcutMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard let shortcut = RaioShortcut(event: event),
                      let session = WindowSession.forWindow(event.window ?? NSApp.keyWindow)
                else { return false }
                if !event.isARepeat { shortcut.perform(in: session) }
                return true
            }
            return handled ? nil : event
        }
        RaioLog.info("Raio \(Raio.version) launched", category: "app")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    #if !RAIO_SKIP_GHOSTTY
    func applicationDidBecomeActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(false)
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        #if !RAIO_SKIP_GHOSTTY
        GhosttyRuntime.shared.shutdown()
        #endif
    }
}

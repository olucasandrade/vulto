import AppKit
import RaioCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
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

    func applicationWillTerminate(_ notification: Notification) {
        GhosttyRuntime.shared.shutdown()
    }
    #endif
}

#if !RAIO_SKIP_GHOSTTY
import AppKit
import GhosttyKit
import RaioCore

@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private(set) var completionColor = NSColor.white.withAlphaComponent(0.5).cgColor
    let surfaces = NSHashTable<GhosttyTerminalSurface>.weakObjects()

    private init() {
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty") else { return }
        setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS,
              let config = ghostty_config_new()
        else {
            RaioLog.error("Ghostty initialization failed", category: "surface")
            return
        }
        defer { ghostty_config_free(config) }
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        ghostty_config_finalize(config)
        var foreground = ghostty_config_color_s()
        let hasForeground = "foreground".withCString { ghostty_config_get(config, &foreground, $0, 10) }
        if hasForeground {
            completionColor = NSColor(
                srgbRed: Double(foreground.r) / 255, green: Double(foreground.g) / 255,
                blue: Double(foreground.b) / 255, alpha: 0.5
            ).cgColor
        }


        var callbacks = ghostty_runtime_config_s()
        callbacks.supports_selection_clipboard = false
        callbacks.wakeup_cb = { _ in
            DispatchQueue.main.async {
                if let app = GhosttyRuntime.shared.app { ghostty_app_tick(app) }
            }
        }
        callbacks.action_cb = { _, target, action in
            MainActor.assumeIsolated {
                GhosttyRuntime.handle(target, action)
            }
        }
        callbacks.close_surface_cb = { userdata, processAlive in
            MainActor.assumeIsolated {
                guard let view = GhosttyRuntime.view(userdata) else { return }
                DispatchQueue.main.async { [weak view] in
                    view?.requestWindowClose(confirm: processAlive)
                }
            }
        }
        callbacks.read_clipboard_cb = { userdata, location, state, mimes, count, list in
            MainActor.assumeIsolated {
                GhosttyRuntime.readClipboard(userdata, location, state, mimes, count, list)
            }
        }
        callbacks.confirm_read_clipboard_cb = { userdata, confirm, state, request in
            MainActor.assumeIsolated {
                guard let view = GhosttyRuntime.view(userdata), let surface = view.surface else { return }
                // Only user-initiated paste can proceed after explicit confirmation.
                guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE,
                      let confirm,
                      view.confirm("Paste potentially unsafe text into the terminal?")
                else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                var complete = ghostty_clipboard_complete_s(
                    contents: confirm.pointee.contents, contents_len: confirm.pointee.contents_len,
                    available: nil, available_len: 0, confirmed: true, remember: false
                )
                ghostty_surface_complete_clipboard_request(surface, &complete, state)
            }
        }
        callbacks.write_clipboard_cb = { userdata, location, contents, count, confirm in
            MainActor.assumeIsolated {
                guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents,
                      let entry = UnsafeBufferPointer(start: contents, count: count).first(where: {
                          $0.mime.map { String(cString: $0) == "text/plain" } ?? false
                      }), let bytes = entry.data,
                      let text = String(bytes: UnsafeRawBufferPointer(start: bytes, count: entry.len), encoding: .utf8)
                else { return }
                if confirm && GhosttyRuntime.view(userdata)?.confirm("Allow the terminal to write to the clipboard?") != true {
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }

        app = ghostty_app_new(&callbacks, config)
        if let app { ghostty_app_set_focus(app, NSApp.isActive) }
    }

    func shutdown() {
        guard let app else { return }
        for view in surfaces.allObjects { view.destroySurface() }
        self.app = nil
        ghostty_app_free(app)
    }

    func setActive(_ active: Bool) {
        if let app { ghostty_app_set_focus(app, active) }
    }

    private static func view(_ userdata: UnsafeMutableRawPointer?) -> GhosttyTerminalSurface? {
        userdata.map { Unmanaged<GhosttyTerminalSurface>.fromOpaque($0).takeUnretainedValue() }
    }

    private static func handle(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
              let view = view(ghostty_surface_userdata(surface))
        else { return false }

        switch action.tag {
        case GHOSTTY_ACTION_PWD:
            if let path = action.action.pwd.pwd { view.workingDirectory = String(cString: path) }
        case GHOSTTY_ACTION_NEW_TAB:
            DispatchQueue.main.async { [weak view] in view?.openTab?() }
        case GHOSTTY_ACTION_NEW_WINDOW:
            DispatchQueue.main.async { [weak view] in view?.openWindow?() }
        case GHOSTTY_ACTION_CLOSE_WINDOW, GHOSTTY_ACTION_CLOSE_TAB:
            ghostty_surface_request_close(surface)
        case GHOSTTY_ACTION_RING_BELL:
            NSSound.beep()
        default:
            return false
        }
        return true
    }

    private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ state: UnsafeMutableRawPointer?,
        _ mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        _ count: Int,
        _ list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, !list, let surface = view(userdata)?.surface,
              let mimes, UnsafeBufferPointer(start: mimes, count: count).contains(where: {
                  $0.map { String(cString: $0) == "text/plain" } ?? false
              })
        else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        "text/plain".withCString { mime in
            text.withCString { bytes in
                var entry = ghostty_clipboard_content_s(mime: mime, data: bytes, len: text.utf8.count)
                withUnsafePointer(to: &entry) {
                    var complete = ghostty_clipboard_complete_s(
                        contents: $0, contents_len: 1, available: nil, available_len: 0,
                        confirmed: false, remember: false
                    )
                    ghostty_surface_complete_clipboard_request(surface, &complete, state)
                }
            }
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }
}
#endif

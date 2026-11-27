import AppKit
import Carbon.HIToolbox
import RaioCore
import SwiftUI

@MainActor
final class QuickTerminalController {
    static let sceneID = "quick-terminal"
    static let shared = QuickTerminalController()

    var open: (() -> Void)?
    private weak var window: NSWindow?
    private var previousApp: NSRunningApplication?
    private var hotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var opening = false

    func registerHotKey() {
        guard hotKey == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let handlerStatus = InstallEventHandler(target, { _, event, _ in
            var id = EventHotKeyID()
            guard let event,
                  GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x5241494F, id.id == 1
            else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { QuickTerminalController.shared.toggle() }
            return noErr
        }, 1, &event, nil, &eventHandler)
        guard handlerStatus == noErr else { return }
        let id = EventHotKeyID(signature: 0x5241494F, id: 1)
        if RegisterEventHotKey(UInt32(kVK_ANSI_Grave), UInt32(controlKey), id, target, 0, &hotKey) != noErr {
            unregisterHotKey()
        }
    }

    func unregisterHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        hotKey = nil
        eventHandler = nil
    }

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        opening = false
        window.tabbingMode = .disallowed
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        place(window)
    }

    func detach(_ window: NSWindow) {
        if self.window === window { self.window = nil }
    }

    func toggle() {
        if let window, window.isVisible {
            window.orderOut(nil)
            previousApp?.activate()
            previousApp = nil
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
        if let window {
            place(window)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else if !opening, let open {
            opening = true
            NSApp.activate()
            open()
        }
    }

    private func place(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? window.screen ?? NSScreen.main
        else { return }
        let settingsURL = RaioPaths.settingsFile(home: FileManager.default.homeDirectoryForCurrentUser)
        let edge = SettingsStore.load(from: settingsURL).quickTerminalEdge
        window.setFrame(Self.frame(for: edge, in: screen.visibleFrame), display: true)
    }

    static func frame(for edge: QuickTerminalEdge, in screen: CGRect) -> CGRect {
        let width = min(screen.width, max(400, (screen.width * 0.46).rounded()))
        let height = min(screen.height, max(225, (screen.height * 0.46).rounded()))
        switch edge {
        case .top:
            return CGRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
        case .bottom:
            return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: height)
        case .left:
            return CGRect(x: screen.minX, y: screen.minY, width: width, height: screen.height)
        case .right:
            return CGRect(x: screen.maxX - width, y: screen.minY, width: width, height: screen.height)
        }
    }
}

struct QuickTerminalWindowReader: NSViewRepresentable {
    func makeNSView(context: Context) -> Reader { Reader(frame: .zero) }
    func updateNSView(_ nsView: Reader, context: Context) {}

    final class Reader: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: window
            )
            QuickTerminalController.shared.attach(window)
        }

        @objc private func windowWillClose(_ note: Notification) {
            if let window = note.object as? NSWindow { QuickTerminalController.shared.detach(window) }
        }
    }
}

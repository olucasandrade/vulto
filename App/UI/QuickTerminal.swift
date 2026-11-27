import AppKit
import Carbon.HIToolbox
import QuartzCore
import VultoCore
import SwiftUI

@MainActor
final class QuickTerminalController {
    static let shared = QuickTerminalController()

    var openTerminal: (() -> Void)?
    var openSettings: (() -> Void)?
    private(set) var window: NSWindow?
    private var previousApp: NSRunningApplication?
    private var hotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var wantsVisible = false
    private var animation = UUID()
    private var hiddenFrame: CGRect?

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

    private func createWindow() -> NSWindow {
        let window = QuickTerminalWindow(
            contentRect: CGRect(x: 0, y: 0, width: 650, height: 300),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.animationBehavior = .none
        window.contentViewController = NSHostingController(rootView: TerminalWindow(isQuickTerminal: true))
        self.window = window
        return window
    }

    func detach(_ window: NSWindow) {
        guard self.window === window else { return }
        self.window = nil
        wantsVisible = false
        hiddenFrame = nil
        animation = UUID()
    }

    func toggle() {
        wantsVisible.toggle()
        if !wantsVisible {
            if let window { hide(window) }
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        let target = window ?? createWindow()
        show(target, fromEdge: !target.isVisible)
    }

    private func show(_ window: NSWindow, fromEdge: Bool) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? window.screen ?? NSScreen.main
        else { return }
        let settingsURL = VultoPaths.settingsFile(home: FileManager.default.homeDirectoryForCurrentUser)
        let edge = SettingsStore.load(from: settingsURL).quickTerminalEdge
        let destination = Self.frame(for: edge, in: screen.visibleFrame)
        let outside = Self.outsideFrame(for: edge, shown: destination, screen: screen.frame)
        hiddenFrame = outside
        if fromEdge, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(outside, display: false)
        }
        window.alphaValue = 1
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        animate(window, to: destination, showing: true)
    }

    private func hide(_ window: NSWindow) {
        guard let hiddenFrame, window.isVisible else {
            window.orderOut(nil)
            return
        }
        animate(window, to: hiddenFrame, showing: false)
    }

    private func animate(_ window: NSWindow, to frame: CGRect, showing: Bool) {
        let token = UUID()
        animation = token
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0 : showing ? 0.24 : 0.19
            context.timingFunction = CAMediaTimingFunction(name: showing ? .easeOut : .easeIn)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self, weak window] in
            DispatchQueue.main.async {
                guard let self, let window, self.animation == token else { return }
                if !showing {
                    window.orderOut(nil)
                    self.previousApp?.activate()
                    self.previousApp = nil
                }
            }
        }
    }

    static func outsideFrame(for edge: QuickTerminalEdge, shown: CGRect, screen: CGRect) -> CGRect {
        switch edge {
        case .top: CGRect(origin: CGPoint(x: shown.minX, y: screen.maxY), size: shown.size)
        case .bottom: CGRect(origin: CGPoint(x: shown.minX, y: screen.minY - shown.height), size: shown.size)
        case .left: CGRect(origin: CGPoint(x: screen.minX - shown.width, y: shown.minY), size: shown.size)
        case .right: CGRect(origin: CGPoint(x: screen.maxX, y: shown.minY), size: shown.size)
        }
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

private final class QuickTerminalWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func close() {
        super.close()
        QuickTerminalController.shared.detach(self)
    }
}

private struct QuickTerminalEnvironment: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isQuickTerminal: Bool {
        get { self[QuickTerminalEnvironment.self] }
        set { self[QuickTerminalEnvironment.self] = newValue }
    }
}

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Observation
import QuartzCore
import VultoCore
import SwiftUI

@MainActor
@Observable
final class QuickTerminalController {
    static let shared = QuickTerminalController()

    var openTerminal: (() -> Void)?
    var openChatWindow: ((TerminalWindowRequest) -> Void)?
    var openSettings: (() -> Void)?
    private(set) var window: NSWindow?
    private(set) var edge: QuickTerminalEdge = .top
    private var extents: [QuickTerminalEdge: CGFloat] = [:]
    private var hotKey: EventHotKeyRef?
    private var registeredStroke: ShortcutStroke?
    private var eventHandler: EventHandlerRef?
    private var outsideClickMonitors: [Any] = []
    private var wantsVisible = false
    var isPresented: Bool { wantsVisible }
    private var animation = UUID()
    private var tabFocusTransition: UUID?
    private var activityFocus: (tab: UUID, focus: () -> Void)?
    private var hiddenFrame: CGRect?

    func registerHotKey() {
        if let stroke = ShortcutSettings.shared.bindings(.quickTerminal).first {
            _ = registerHotKey(stroke)
        } else {
            unregisterHotKey()
        }
    }

    func registerHotKey(_ stroke: ShortcutStroke) -> Bool {
        if registeredStroke == stroke { return true }
        guard let keyCode = stroke.keyCode else { return false }
        let previous = registeredStroke
        unregisterHotKey()
        if installHotKey(keyCode: keyCode, modifiers: stroke.carbonModifiers) {
            registeredStroke = stroke
            return true
        }
        if let previous, let keyCode = previous.keyCode,
           installHotKey(keyCode: keyCode, modifiers: previous.carbonModifiers) {
            registeredStroke = previous
        }
        return false
    }

    private func installHotKey(keyCode: UInt16, modifiers: UInt32) -> Bool {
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
        guard handlerStatus == noErr else { return false }
        let id = EventHotKeyID(signature: 0x5241494F, id: 1)
        if RegisterEventHotKey(UInt32(keyCode), modifiers, id, target, 0, &hotKey) != noErr {
            unregisterHotKey()
            return false
        }
        return true
    }

    func unregisterHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        hotKey = nil
        registeredStroke = nil
        eventHandler = nil
    }

    private func createWindow() -> NSWindow {
        let window = QuickTerminalWindow(
            contentRect: CGRect(x: 0, y: 0, width: 650, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.tabbingMode = .disallowed
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.animationBehavior = .none
        let host = NSHostingController(rootView: QuickTerminalContent(controller: self))
        // The controller's edge frame already accounts for screen insets.
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentViewController = host
        self.window = window
        return window
    }

    func detach(_ window: NSWindow) {
        guard self.window === window else { return }
        self.window = nil
        stopMonitoringOutsideClicks()
        activityFocus = nil
        wantsVisible = false
        hiddenFrame = nil
        animation = UUID()
    }

    func toggle() {
        let isVisibleHere = window?.isVisible == true && window?.isOnActiveSpace == true
        if wantsVisible, isVisibleHere {
            hide()
            return
        }

        let target = window ?? createWindow()
        wantsVisible = true
        show(target, fromEdge: !isVisibleHere)
    }

    func hide() {
        guard wantsVisible, let window else { return }
        wantsVisible = false
        WindowSession.forWindow(window)?.closePalette(restoreFocus: false)
        stopMonitoringOutsideClicks()
        hide(window)
    }

    func presentChatWindow(_ request: TerminalWindowRequest) {
        guard let openChatWindow else { return }
        hide()
        NSApp.activate()
        openChatWindow(request)
    }

    func revealTab(_ tab: UUID, alreadySelected: Bool, select: () -> Void, focus: @escaping () -> Void) {
        guard let window else { return }
        let needsReveal = !wantsVisible || !window.isVisible
        wantsVisible = true
        activityFocus = alreadySelected ? nil : (tab, focus)
        select()
        if needsReveal { show(window, fromEdge: false) }
        window.makeKeyAndOrderFront(nil)
        if alreadySelected { focus() }
    }

    func focusRevealedTab(_ tab: UUID) -> Bool {
        guard let activityFocus, activityFocus.tab == tab else { return false }
        self.activityFocus = nil
        activityFocus.focus()
        return true
    }

    func updateTabSelection(_ update: () -> Void) {
        guard let window, wantsVisible, window.isKeyWindow else {
            update()
            return
        }
        let token = UUID()
        tabFocusTransition = token
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        update()
        // Removing the focused tab can temporarily release a nonactivating panel's key focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self, weak window] in
            guard let self, self.tabFocusTransition == token else { return }
            self.tabFocusTransition = nil
            guard let window, self.window === window, self.wantsVisible, !window.isKeyWindow else { return }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
               NSApp.keyWindow == nil || NSApp.keyWindow === window {
                window.makeKeyAndOrderFront(nil)
                self.retryFocus(window, animation: self.animation, attempts: 10)
            }
        }
    }

    func resize(by delta: CGFloat) {
        let direction: CGFloat = edge == .left || edge == .top ? 1 : -1
        resizeExtent(by: direction * delta)
    }

    func resizeExtent(by delta: CGFloat) {
        guard wantsVisible, let window, let screen = window.screen else { return }
        let horizontal = edge == .left || edge == .right
        let extent = horizontal ? window.frame.width : window.frame.height
        let destination = Self.frame(for: edge, in: screen.visibleFrame, extent: extent + delta)
        extents[edge] = horizontal ? destination.width : destination.height
        hiddenFrame = Self.outsideFrame(for: edge, shown: destination, screen: screen.frame)
        window.setFrame(destination, display: true)
    }

    private func show(_ window: NSWindow, fromEdge: Bool) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? window.screen ?? NSScreen.main
        else { return }
        let settingsURL = VultoPaths.settingsFile(home: FileManager.default.homeDirectoryForCurrentUser)
        edge = SettingsStore.load(from: settingsURL).quickTerminalEdge
        let destination = Self.frame(for: edge, in: screen.visibleFrame, extent: extents[edge])
        let outside = Self.outsideFrame(for: edge, shown: destination, screen: screen.frame)
        hiddenFrame = outside
        if fromEdge, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(outside, display: false)
        }
        window.alphaValue = 1
        window.orderFrontRegardless()
        startMonitoringOutsideClicks()
        animate(window, to: destination, showing: true)
    }

    private func startMonitoringOutsideClicks() {
        guard outsideClickMonitors.isEmpty else { return }
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleOutsideClick(event) }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleOutsideClick(event) }
        }
        outsideClickMonitors = [local, global].compactMap { $0 }
    }

    private func stopMonitoringOutsideClicks() {
        for monitor in outsideClickMonitors { NSEvent.removeMonitor(monitor) }
        outsideClickMonitors.removeAll()
    }

    private func handleOutsideClick(_ event: NSEvent) {
        guard wantsVisible, let window, window.isVisible, window.isOnActiveSpace else { return }

        if let clickedWindow = event.window {
            guard clickedWindow !== window, clickedWindow.sheetParent == nil, clickedWindow.parent == nil,
                  !Self.isPopupLevel(clickedWindow.level.rawValue)
            else { return }
            if let session = WindowSession.forWindow(clickedWindow),
               session.chatWindow === clickedWindow, session.activityWindow === window { return }
        } else {
            // Window Server records the click target before transient menus can move or close.
            guard let event = event.cgEvent,
                  let target = CGWindowID(exactly: event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
                  target != kCGNullWindowID, Int(target) != window.windowNumber,
                  let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, target) as? [[String: Any]],
                  let level = info.first?[kCGWindowLayer as String] as? Int,
                  !Self.isPopupLevel(level)
            else { return }
        }
        hide()
    }

    private static func isPopupLevel(_ level: Int) -> Bool {
        level >= NSWindow.Level.modalPanel.rawValue && level != Int(CGWindowLevelForKey(.dockWindow))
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
                if showing {
                    window.makeKeyAndOrderFront(nil)
                    self.retryFocus(window, animation: token, attempts: 10)
                } else {
                    window.orderOut(nil)
                }
            }
        }
    }

    private func retryFocus(_ window: NSWindow, animation token: UUID, attempts: Int) {
        guard attempts > 0, !window.isKeyWindow else { return }
        // Activation can take several run loop turns, especially on a display with no Vulto windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self, weak window] in
            guard let self, let window, self.animation == token, !window.isKeyWindow else { return }
            window.makeKeyAndOrderFront(nil)
            self.retryFocus(window, animation: token, attempts: attempts - 1)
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

    static func frame(for edge: QuickTerminalEdge, in screen: CGRect, extent: CGFloat? = nil) -> CGRect {
        let width = min(screen.width, max(400, extent ?? (screen.width * 0.46).rounded()))
        let height = min(screen.height, max(225, extent ?? (screen.height * 0.46).rounded()))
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

private final class QuickTerminalWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func close() {
        super.close()
        QuickTerminalController.shared.detach(self)
    }
}

struct QuickTerminalMinimizeButton: View {
    let appearance: TerminalAppearance
    @State private var shortcuts = ShortcutSettings.shared

    var body: some View {
        Button("Minimize Quick Terminal", systemImage: "minus") {
            QuickTerminalController.shared.hide()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(TerminalActionStyle(quiet: true))
        .font(appearance.font(at: 11))
        .foregroundStyle(appearance.foreground)
        .layoutPriority(1)
        .help("Minimize Quick Terminal (\(shortcuts.label(.quickTerminal)))")
    }
}

private struct QuickTerminalContent: View {
    let controller: QuickTerminalController
    @State private var shortcuts = ShortcutSettings.shared
    @State private var tabs: [Tab]
    @State private var selectedID: UUID

    private struct Tab: Identifiable {
        let id = UUID()
        var directory: String?
    }

    init(controller: QuickTerminalController) {
        self.controller = controller
        let first = Tab()
        _tabs = State(initialValue: [first])
        _selectedID = State(initialValue: first.id)
    }

    private var appearance: TerminalAppearance {
        #if VULTO_SKIP_GHOSTTY
        TerminalAppearance()
        #else
        GhosttyRuntime.shared.appearance
        #endif
    }

    private var resizePlacement: (edge: Edge.Set, alignment: Alignment, vertical: Bool) {
        switch controller.edge {
        case .top: (.bottom, .bottom, false)
        case .bottom: (.top, .top, false)
        case .left: (.trailing, .trailing, true)
        case .right: (.leading, .leading, true)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let resize = resizePlacement
            VStack(spacing: 0) {
                if tabs.count > 1 { tabBar }
                ZStack {
                    ForEach(tabs) { tab in
                        let selected = selectedID == tab.id
                        TerminalWindow(isQuickTerminal: true, initialDirectory: tab.directory)
                            .environment(\.quickTerminalTab, QuickTerminalTabActions(
                                id: tab.id, selected: selected, add: addTab, close: { closeTab(tab.id) },
                                move: moveBetweenTabs,
                                reveal: { focus in
                                    guard tabs.contains(where: { $0.id == tab.id }) else { return }
                                    controller.revealTab(tab.id, alreadySelected: selectedID == tab.id,
                                                         select: { selectedID = tab.id }, focus: focus)
                                }
                            ))
                            .opacity(selected ? 1 : 0)
                            .allowsHitTesting(selected)
                            .accessibilityHidden(!selected)
                    }
                }
            }
            .padding(resize.edge, resize.edge == .top && tabs.count == 1 ? 0 : 9)
            .background(appearance.panel)
            .overlay(alignment: resize.alignment) {
                TerminalResizeHandle(
                    vertical: resize.vertical, length: resize.vertical ? geometry.size.height : geometry.size.width,
                    appearance: appearance, label: "Resize Quick Terminal", showsDivider: false, resize: controller.resize
                )
                .frame(width: resize.vertical ? 9 : geometry.size.width, height: resize.vertical ? geometry.size.height : 9)
                .help("Resize Quick Terminal (\(shortcuts.label(.shrinkQuickTerminal)) / \(shortcuts.label(.expandQuickTerminal)))")
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(tabs) { tab in
                        let selected = selectedID == tab.id
                        let title = tab.directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Terminal"
                        Button(title, systemImage: "terminal") {
                            selectTab(tab.id)
                        }
                        .buttonStyle(TerminalActionStyle(quiet: !selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help("\(title) (\(shortcuts.label(.previousSession)) / \(shortcuts.label(.nextSession)))")
                    }
                }
            }
            .scrollIndicators(.hidden)
            Button("New Tab", systemImage: "plus") {
                let directory = WindowSession.forWindow(controller.window)?.workingDirectory
                addTab(directory)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(TerminalActionStyle(quiet: true))
            .help("New Tab (\(shortcuts.label(.tab)))")
        }
        .font(appearance.font(at: 11))
        .foregroundStyle(appearance.foreground)
        .padding(.horizontal, 8)
    }

    private func moveBetweenTabs(by offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
        selectTab(tabs[(index + offset + tabs.count) % tabs.count].id)
    }

    private func selectTab(_ id: UUID) {
        controller.updateTabSelection { selectedID = id }
    }

    private func addTab(_ directory: String?) {
        let tab = Tab(directory: directory)
        controller.updateTabSelection {
            tabs.append(tab)
            selectedID = tab.id
        }
    }

    private func closeTab(_ id: UUID) -> Bool {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        controller.updateTabSelection {
            tabs.remove(at: index)
            if selectedID == id { selectedID = tabs[min(index, tabs.count - 1)].id }
        }
        return true
    }
}

struct QuickTerminalTabActions {
    let id: UUID
    let selected: Bool
    let add: (String) -> Void
    let close: () -> Bool
    let move: (Int) -> Void
    let reveal: (@escaping () -> Void) -> Void
}

private struct QuickTerminalTabEnvironment: EnvironmentKey {
    static var defaultValue: QuickTerminalTabActions? { nil }
}

private struct QuickTerminalEnvironment: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var quickTerminalTab: QuickTerminalTabActions? {
        get { self[QuickTerminalTabEnvironment.self] }
        set { self[QuickTerminalTabEnvironment.self] = newValue }
    }

    var isQuickTerminal: Bool {
        get { self[QuickTerminalEnvironment.self] }
        set { self[QuickTerminalEnvironment.self] = newValue }
    }
}

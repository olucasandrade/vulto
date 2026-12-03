import AppKit
import VultoCore

@MainActor
final class ActivityIndicatorController: NSObject, NSMenuDelegate {
    static let shared = ActivityIndicatorController()

    private let clock = ContinuousClock()
    private let epoch = ContinuousClock.now
    private let origins = NSMapTable<NSUUID, WindowSession>.strongToWeakObjects()
    private var state = ActivityState(enabled: false)
    private var notchPanel: ActivityNotchPanel?
    private var statusItem: NSStatusItem?
    private var observingDisplay = false
    private var displayedItem: ActivityState.Item?
    private let menu = NSMenu()
    private var menuIsOpen = false
    private var deadline: Duration?
    private var timer: Task<Void, Never>?
    private var started = false

    private var now: Duration { epoch.duration(to: clock.now) }

    func start() {
        guard !started else { return }
        started = true
        menu.delegate = self
        menu.autoenablesItems = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged), name: .vultoSettingsChanged, object: nil
        )
        settingsChanged()
    }

    func stop() {
        started = false
        observeDisplay(false)
        NotificationCenter.default.removeObserver(self)
        timer?.cancel()
        timer = nil
        deadline = nil
        menu.delegate = nil
        menu.cancelTracking()
        menuIsOpen = false
        menu.removeAllItems()
        hideNotch()
        removeStatusItem()
        origins.removeAllObjects()
        SessionList.shared.attention = [:]
        state = ActivityState(enabled: false)
    }

    func register(_ session: WindowSession) {
        origins.setObject(session, forKey: session.id as NSUUID)
    }

    func unregister(_ session: WindowSession) {
        origins.removeObject(forKey: session.id as NSUUID)
        apply(.removePane(session.id))
    }

    func finishChat(_ id: ActivityState.ID, outcome: ActivityState.Outcome) {
        let session = origin(id)
        let inView = NSApp.isActive && (session?.chatWindow?.isKeyWindow == true
            || (session?.panelVisible == true && session?.activityWindow?.isKeyWindow == true))
            && WindowSession.current === session
        apply(.finish(id, outcome, chatOutOfView: !inView))
    }

    func apply(_ event: ActivityState.Event) {
        let time = now
        var announcement: String?
        if state.isEnabled, case .request(let id, let token, let kind) = event, !state.hasRequest(id, token: token) {
            state.apply(event, at: time)
            if state.hasRequest(id, token: token) {
                announcement = kind == .approval ? "Vulto approval needed" : "Vulto reply needed"
            }
        } else {
            state.apply(event, at: time)
        }
        refresh(at: time)
        if let announcement {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    func openFromMenu() {
        let items = currentItems(at: now)
        guard let first = items.first else { return }
        if items.count == 1 {
            select(first)
            return
        }
        showActivityMenu()
    }

    private func showActivityMenu() {
        menuNeedsUpdate(menu)
        guard !menu.items.isEmpty else { return }
        var location = NSEvent.mouseLocation
        if let notchPanel, notchPanel.isVisible {
            location = NSPoint(x: notchPanel.frame.minX, y: notchPanel.frame.minY)
        } else if let button = statusItem?.button, let window = button.window, window.isVisible, window.isOnActiveSpace {
            let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
            location = window.convertPoint(toScreen: button.convert(NSPoint(x: button.bounds.minX, y: bottom), to: nil))
        }
        menu.popUp(positioning: nil, at: location, in: nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let time = now
        let items = currentItems(at: time)
        menu.removeAllItems()
        for item in items {
            let source = item.terminalAgent?.rawValue ?? (item.id.source == .chat ? "AI Chat" : "Terminal")
            let pane = String(item.id.pane.uuidString.prefix(4))
            let title = "\(source) · \(item.title)"
            let detail = "Pane \(pane) · \(item.detail(at: time))"
            let row = NSMenuItem(title: title, action: #selector(selectMenuItem(_:)), keyEquivalent: "")
            if #available(macOS 14.4, *) {
                row.subtitle = detail
            } else {
                row.title = "\(title) · \(detail)"
            }
            row.target = self
            row.image = item.statusImage
            row.representedObject = item
            menu.addItem(row)
        }
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        refresh(at: now)
    }

    @objc private func selectStatusItem() {
        if let displayedItem { select(displayedItem) }
    }

    @objc private func selectMenuItem(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? ActivityState.Item { select(item) }
    }

    @objc private func settingsChanged() {
        let url = VultoPaths.settingsFile(home: FileManager.default.homeDirectoryForCurrentUser)
        apply(.enabled(SettingsStore.load(from: url).showCommandActivity))
    }

    @objc private func displayChanged(_: Notification) { refresh(at: now) }

    private func observeDisplay(_ observing: Bool) {
        guard observingDisplay != observing else { return }
        observingDisplay = observing
        let appEvents = [NSApplication.didChangeScreenParametersNotification]
        let workspaceEvents = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification]
        for (center, names) in [(NotificationCenter.default, appEvents), (NSWorkspace.shared.notificationCenter, workspaceEvents)] {
            for name in names {
                if observing {
                    center.addObserver(self, selector: #selector(displayChanged(_:)), name: name, object: nil)
                } else {
                    center.removeObserver(self, name: name, object: nil)
                }
            }
        }
    }

    private func origin(_ id: ActivityState.ID) -> WindowSession? {
        origins.object(forKey: id.pane as NSUUID)
    }

    private func currentItems(at time: Duration) -> [ActivityState.Item] {
        state.advance(to: time)
        return state.items(at: time).filter { origin($0.id)?.activityWindow != nil }
    }

    private func select(_ item: ActivityState.Item) {
        let time = now
        guard currentItems(at: time).contains(item), let session = origin(item.id) else {
            refresh(at: time)
            return
        }
        state.apply(.acknowledge(item.id), at: time)
        session.revealActivity(item)
        refresh(at: now)
    }

    private func refresh(at time: Duration) {
        let items = currentItems(at: time)
        var attention: [UUID: ActivityState.Item] = [:]
        for item in items where attention[item.id.pane] == nil {
            if case .waiting = item.status { attention[item.id.pane] = item }
        }
        if SessionList.shared.attention != attention { SessionList.shared.attention = attention }
        defer { scheduleUpdate(at: time) }
        if menuIsOpen {
            // Keep the item under the pointer stable. Selection revalidates the captured activity.
            if items.isEmpty { menu.cancelTracking() }
            return
        }
        guard started, let first = items.first else {
            hideNotch()
            removeStatusItem()
            observeDisplay(false)
            return
        }
        observeDisplay(true)
        if let placement = ActivityNotchPanel.placement() {
            removeStatusItem()
            showNotch(frame: placement.frame, sideWidth: placement.sideWidth, item: first, count: items.count)
        } else {
            hideNotch()
            showStatusItem(first, count: items.count)
        }
    }

    private func showNotch(frame: CGRect, sideWidth: CGFloat, item: ActivityState.Item, count: Int) {
        let view = ActivityNotchView(
            id: item, appIcon: NSApp.applicationIconImage ?? NSImage(), statusSymbol: item.statusSymbol,
            sideWidth: sideWidth, count: count,
            summary: item.summary(count: count), tooltip: item.tooltip(count: count),
            open: { [weak self] in
                if count == 1 { self?.select(item) }
                else { self?.showActivityMenu() }
            }
        )
        let panel = notchPanel ?? ActivityNotchPanel(frame: frame, view: view)
        notchPanel = panel
        panel.show(frame: frame, view: view)
    }

    private func hideNotch() {
        notchPanel?.orderOut(nil)
        notchPanel = nil
    }

    private func showStatusItem(_ first: ActivityState.Item, count: Int) {
        let item: NSStatusItem
        if let statusItem {
            item = statusItem
        } else {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem = item
        }
        guard let button = item.button else { return }

        let grouped = count > 1
        displayedItem = grouped ? nil : first
        item.menu = grouped ? menu : nil
        if !grouped {
            button.target = self
            button.action = #selector(selectStatusItem)
        }
        button.image = first.statusImage
        button.imagePosition = .imageLeading
        switch first.status {
        case .running:
            button.title = grouped ? count.formatted() : ""
        default:
            button.title = grouped ? "\(first.title) · \(count)" : first.title
        }
        button.setAccessibilityLabel(first.summary(count: count))
        button.toolTip = first.tooltip(count: count)
    }

    private func removeStatusItem() {
        displayedItem = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func scheduleUpdate(at time: Duration) {
        let next = started ? state.nextUpdate(after: time) : nil
        guard deadline != next else { return }
        timer?.cancel()
        timer = nil
        deadline = next
        guard let next else { return }
        timer = Task { [weak self, clock, epoch] in
            do { try await clock.sleep(until: epoch.advanced(by: next), tolerance: .milliseconds(35)) }
            catch { return }
            guard let self else { return }
            deadline = nil
            timer = nil
            refresh(at: now)
        }
    }
}

private extension ActivityState.Item {
    var title: String {
        switch status {
        case .running: "Working"
        case .waiting(.approval): "Approval needed"
        case .waiting(.reply): "Reply needed"
        case .possiblePrompt: "Possible prompt"
        case .ended(.success): id.source == .terminal ? "Finished" : "Reply ready"
        case .ended(.failure): "Failed"
        case .ended(.interrupted): "Stopped"
        case .ended(.unknown): "Ended"
        }
    }

    var statusSymbol: String {
        switch status {
        case .running: "waveform"
        case .waiting(.approval): "hand.raised"
        case .waiting(.reply), .possiblePrompt: "bubble.left"
        case .ended(.success): "checkmark"
        case .ended(.failure): "exclamationmark.triangle"
        case .ended(.interrupted), .ended(.unknown): "stop"
        }
    }

    var statusImage: NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let image = NSImage(systemSymbolName: statusSymbol, accessibilityDescription: title)?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }

    func summary(count: Int) -> String {
        if count > 1 { return "Vulto · \(count) activities · \(title)" }
        return "Vulto · \(title)"
    }

    func tooltip(count: Int) -> String {
        let summary = summary(count: count)
        if case .ended(.failure(let status?)) = self.status, count == 1 { return "\(summary) · Exit \(status)" }
        return summary
    }

    func detail(at time: Duration) -> String {
        if case .ended(.failure(let status?)) = status { return "Exit \(status)" }
        return elapsed(at: time).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}

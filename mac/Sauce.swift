import AppKit
import SwiftUI
#if RELEASE
import Sparkle
#endif

@MainActor
enum Updates {
    #if RELEASE
    private static let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    static func check() {
        #if RELEASE
        controller.checkForUpdates(nil)
        #else
        let alert = NSAlert()
        alert.messageText = "Local build of Sauce"
        alert.informativeText = "This build has no signed update feed. Install a GitHub release to check for updates in Sauce."
        alert.runModal()
        #endif
    }
}

// The shelf is intentionally nonactivating. Its first click must reach
// the control even while another application is frontmost.
final class ShelfHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MenuHint: View {
    let item: Item
    let needsAccess: Bool
    let manage: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Click \(item.name) in the menu bar above").fontWeight(.semibold).lineLimit(1)
                Text(needsAccess ? "macOS denied access to this copy of Sauce." : "This app didn’t open its menu directly.")
                    .foregroundStyle(.secondary).font(.caption)
            }
            Spacer(minLength: 0)
            if needsAccess { Button("Manage…", action: manage) }
            Button(action: close) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).accessibilityLabel("Hide icon")
        }
        .padding(.horizontal, 16).frame(width: 448, height: 60)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

private struct ShelfMetricValue: View {
    let metric: Metric
    @ObservedObject var stats: Stats

    var body: some View {
        VStack(spacing: 0) {
            Text(metric.label).font(.system(size: 9, weight: .medium))
            Text(stats.shelfValues[metric] ?? "–")
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
        }
        .frame(width: 52, height: 34)
    }
}

private struct ShelfTile: View {
    let item: Item
    let stats: Stats
    let open: (Item?) -> Void
    @State private var hovered = false

    var body: some View {
        Button { open(item) } label: {
            Group {
                if let metric = item.metric {
                    ShelfMetricValue(metric: metric, stats: stats)
                } else {
                    Image(nsImage: item.icon).resizable().frame(width: 24, height: 24)
                        .frame(width: 34, height: 34)
                }
            }
            .background(.primary.opacity(hovered ? 0.12 : 0), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
        .onHover { hovered = $0 }
        .help(item.name)
    }
}

struct Shelf: View {
    let items: [Item]
    let stats: Stats
    let width: CGFloat
    let ready: Bool
    let open: (Item?) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if items.isEmpty {
                Button { open(nil) } label: {
                    Label(ready ? "Add apps" : "Set up Sauce", systemImage: "plus.circle")
                        .padding(.horizontal, 12).frame(height: 32)
                }.buttonStyle(.plain)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(items) { item in
                            ShelfTile(item: item, stats: stats, open: open)
                        }
                    }
                }
                Divider().frame(height: 18)
                Button { open(nil) } label: {
                    Image(systemName: "gearshape").frame(width: 28, height: 32)
                }.buttonStyle(.plain).help("Organize menu bar").accessibilityLabel("Organize menu bar")
            }
        }
        .padding(.horizontal, 7)
        .frame(width: width, height: 44)
        .glassEffect(.regular, in: .capsule)
    }
}

struct HoverTiming {
    private var entered: TimeInterval?
    private var departed: TimeInterval?

    static func contains(_ point: NSPoint, in frame: NSRect) -> Bool {
        // AppKit puts the very top pixel at maxY, excluded by CGRect.contains.
        point.x >= frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y <= frame.maxY
    }

    mutating func update(visible: Bool, overBar: Bool, overShelf: Bool, pressed: Bool, now: TimeInterval) -> Bool {
        // SwiftUI buttons fire on release. Keep their panel present for
        // the entire click, including when a press spans several polls.
        if pressed {
            entered = nil
            departed = nil
            return visible && overShelf
        }
        if overBar { entered = entered ?? now } else { entered = nil }
        if overBar || overShelf { departed = nil } else { departed = departed ?? now }
        let start = (visible ? departed : entered) ?? now
        let elapsed = UInt64(max(0, now - start) * 1000)
        let position = sauce_Pointer(over_bar: overBar, over_row: overShelf)
        return sauce_hover(visible, position, elapsed)
    }
}

#if !TEST_VIEWS
@main
#endif
@MainActor
final class Sauce: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private struct ScreenGeometry {
        let screen: NSScreen
        let frame: NSRect
        let barBottom: CGFloat
    }

    private let stats = Stats()
    private lazy var model = Organizer(stats: stats)
    private var status: NSStatusItem!
    private var window: NSWindow!
    private var shelf: NSPanel!
    private var poll: Timer?
    private var localMotion: Any?
    private var globalMotion: Any?
    private var lastPoint: NSPoint?
    private var lastMotion = 0.0
    private var timer = HoverTiming()
    private var hoveringScreen: NSScreen?
    private var cachedScreens: [ScreenGeometry] = []
    private var pauseReasons = Set<String>()
    private var suppressed = false
    private var menuOpen = false
    private var showingHint = false
    private var refreshTask: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        let controller = Sauce()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "Sauce"
        if let button = status.button {
            button.image = Mark.image(18, template: true)
            button.toolTip = "Sauce"
            button.setAccessibilityLabel("Sauce")
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let menu = NSMenu()
        let main = NSMenu()
        main.addItem(withTitle: "Organize Menu Bar…", action: #selector(showOrganizer), keyEquivalent: ",").target = self
        main.addItem(withTitle: "Stats…", action: #selector(showStats), keyEquivalent: "").target = self
        main.addItem(withTitle: "Welcome to Sauce…", action: #selector(showSetup), keyEquivalent: "").target = self
        main.addItem(withTitle: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "").target = self
        main.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(.separator())
        main.addItem(withTitle: "Quit Sauce", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appMenu = NSMenuItem()
        appMenu.submenu = main
        menu.addItem(appMenu)
        NSApp.mainMenu = menu

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 596, height: 514),
                            styleMask: [.titled, .closable, .miniaturizable, .utilityWindow],
                            backing: .buffered, defer: true)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = panel
        window.title = "Sauce"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        shelf = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        shelf.title = "Sauce Second Bar"
        shelf.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        shelf.isFloatingPanel = true
        shelf.becomesKeyOnlyIfNeeded = true
        shelf.acceptsMouseMovedEvents = true
        shelf.isReleasedWhenClosed = false
        shelf.hidesOnDeactivate = false
        shelf.isOpaque = false
        shelf.backgroundColor = .clear
        shelf.hasShadow = true
        shelf.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        shelf.animationBehavior = .none

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(inventoryChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionDidResign), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionDidBecomeActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        refreshScreenCache()
        stats.willDrag = { [weak self] in self?.dismissShelf() }
        stats.willOpen = { [weak self] in
            guard let self else { return }
            self.dismissShelf()
            self.stopHoverTracking()
        }
        stats.didClose = { [weak self] in
            guard let self, self.pauseReasons.isEmpty else { return }
            self.lastPoint = nil
            self.waitForMotion()
        }
        stats.configure = { [weak self] in self?.showStats() }
        waitForMotion()
        if model.needsSetup {
            DispatchQueue.main.async { [weak self] in self?.showSetup() }
        } else if !model.connected && UserDefaults.standard.data(forKey: Grant.visibility.bookmark) != nil {
            DispatchQueue.main.async { [weak self] in self?.showOrganizer() }
        }
    }

    @objc private func screensChanged() {
        refreshScreenCache()
    }

    private func refreshScreenCache() {
        let thickness = NSStatusBar.system.thickness
        cachedScreens = NSScreen.screens.map { screen in
            let distance = max(screen.safeAreaInsets.top, thickness)
            return ScreenGeometry(screen: screen, frame: screen.frame, barBottom: screen.frame.maxY - distance)
        }
    }

    @objc private func screensDidSleep() { setPaused(true, reason: "screen") }
    @objc private func screensDidWake() { setPaused(false, reason: "screen") }
    @objc private func systemWillSleep() { setPaused(true, reason: "system") }
    @objc private func systemDidWake() { setPaused(false, reason: "system") }
    @objc private func sessionDidResign() { setPaused(true, reason: "session") }
    @objc private func sessionDidBecomeActive() { setPaused(false, reason: "session") }

    private func setPaused(_ paused: Bool, reason: String) {
        let wasPaused = !pauseReasons.isEmpty
        if paused { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        let isPaused = !pauseReasons.isEmpty
        guard wasPaused != isPaused else { return }
        if isPaused {
            stopHoverTracking()
            dismissShelf()
            stats.pause(true)
        } else {
            refreshScreenCache()
            stats.pause(false)
            lastPoint = nil
            if !stats.isOpen { waitForMotion() }
        }
    }

    private func stopHoverTracking() {
        stopWaitingForMotion()
        poll?.invalidate()
        poll = nil
    }

    private func startTracking(every interval: TimeInterval, toleranceRatio: Double = 0.15) {
        guard poll?.timeInterval != interval else { return }
        poll?.invalidate()
        let next = Timer(fireAt: Date(timeIntervalSinceNow: interval), interval: interval,
                         target: self, selector: #selector(track), userInfo: nil, repeats: true)
        next.tolerance = interval * toleranceRatio
        RunLoop.main.add(next, forMode: .common)
        poll = next
    }

    // While idle, wake on the first pointer event with zero polling timers.
    // Remove both monitors during motion so fast mice can't drive the hover loop at device speed.
    private func waitForMotion() {
        guard pauseReasons.isEmpty, !stats.isOpen else { return }
        if globalMotion != nil {
            poll?.invalidate()
            poll = nil
            return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseUp]
        globalMotion = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.motionBegan()
        }
        guard globalMotion != nil else {
            startTracking(every: 0.5, toleranceRatio: 0.30)
            return
        }
        localMotion = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.motionBegan()
            return event
        }
        poll?.invalidate()
        poll = nil
    }

    private func stopWaitingForMotion() {
        if let localMotion { NSEvent.removeMonitor(localMotion) }
        if let globalMotion { NSEvent.removeMonitor(globalMotion) }
        localMotion = nil
        globalMotion = nil
    }

    private func motionBegan() {
        guard globalMotion != nil else { return }
        stopWaitingForMotion()
        lastPoint = nil
        track()
    }

    @objc private func inventoryChanged() {
        guard model.connected else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled, !model.choosing, model.exposed == nil else { return }
            if shelf.isVisible { dismissShelf() }
            model.refresh()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOrganizer()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard window != nil, !model.choosing else { return }
        let allowed = AXIsProcessTrusted()
        if showingHint && allowed && !model.accessible { dismissShelf() }
        model.accessible = allowed
    }

    @objc private func statusClicked() {
        stats.close()
        dismissShelf()
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            guard let button = status.button else { return }
            let menu = NSMenu()
            menu.addItem(withTitle: "Organize Menu Bar…", action: #selector(showOrganizer), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Stats…", action: #selector(showStats), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Welcome to Sauce…", action: #selector(showSetup), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Sauce", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menuOpen = true
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
            menuOpen = false
        } else {
            showOrganizer()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if model.setup != nil { model.finishSetup() }
        if !model.choosing { window.contentView = nil }
    }

    @objc private func checkUpdates() {
        dismissShelf()
        Updates.check()
    }

    @objc private func showSetup() {
        showOrganizer()
        model.setup = .welcome
    }

    @objc private func showStats() {
        showOrganizer()
        model.statsPage = true
    }

    @objc private func showOrganizer() {
        stats.close()
        if model.setup != nil { model.finishSetup() }
        model.statsPage = false
        if !(window.contentView is NSHostingView<OrganizerView>) {
            window.contentView = NSHostingView(rootView: OrganizerView(model: model, stats: stats))
        }
        dismissShelf()
        if !model.choosing {
            model.conceal()
            model.refresh()
            if model.connected { model.accessPage = false }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        ensureOnScreen()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // AppKit can restore a previous frame after the first orderFront.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, window.isVisible else { return }
            ensureOnScreen()
        }
    }

    private func ensureOnScreen() {
        let frame = window.frame
        let title = NSRect(x: frame.minX, y: frame.maxY - 32, width: frame.width, height: 32)
        guard !NSScreen.screens.contains(where: {
            let visible = $0.visibleFrame.intersection(title)
            return visible.width >= 120 && visible.height >= 20
        }) else { return }
        let active = NSScreen.screens.first { HoverTiming.contains(NSEvent.mouseLocation, in: $0.frame) }
        guard let area = (active ?? NSScreen.main)?.visibleFrame else { return }
        let origin = NSPoint(x: (area.midX - frame.width / 2).rounded(),
                             y: (area.midY - frame.height / 2).rounded())
        window.setFrameOrigin(origin)
    }

    private func showHint(_ item: Item, on screen: NSScreen, bottom: CGFloat) {
        guard model.exposed == item.id else { return }
        showingHint = true
        let hint = MenuHint(item: item, needsAccess: !model.accessible) { [weak self] in
            self?.showOrganizer()
            self?.model.accessPage = true
        } close: { [weak self] in
            self?.dismissShelf()
            self?.model.conceal()
        }
        shelf.contentView = ShelfHost(rootView: hint)
        let x = min(max(screen.frame.minX + 8, shelf.frame.midX - 224), screen.frame.maxX - 456)
        shelf.setFrame(NSRect(x: x, y: bottom - 65, width: 448, height: 60), display: true)
        shelf.orderFrontRegardless()
        startTracking(every: 0.25, toleranceRatio: 0.25)
    }

    private func dismissShelf() {
        showingHint = false
        shelf?.orderOut(nil)
        stats.showShelf(false)
        timer = HoverTiming()
        suppressed = true
    }

    @objc private func track() {
        if showingHint {
            if model.exposed == nil || (NSEvent.pressedMouseButtons != 0 && !shelf.frame.contains(NSEvent.mouseLocation)) {
                dismissShelf()
                waitForMotion()
            }
            return
        }
        if stats.isOpen { stopHoverTracking(); return }
        let point = NSEvent.mouseLocation
        let visible = shelf.isVisible
        let now = ProcessInfo.processInfo.systemUptime
        if lastPoint != point {
            stopWaitingForMotion()
            lastPoint = point
            lastMotion = now
        } else if !visible && now - lastMotion > 0.6 {
            // A stationary pointer has already completed its dwell. Sleep until
            // the next pointer event instead of polling while idle.
            waitForMotion()
            return
        }
        if cachedScreens.isEmpty { refreshScreenCache() }
        guard let geometry = cachedScreens.first(where: { HoverTiming.contains(point, in: $0.frame) }) else {
            if visible { dismissShelf() }
            startTracking(every: 0.20, toleranceRatio: 0.25)
            return
        }
        let screen = geometry.screen
        let bottom = geometry.barBottom
        let overBar = point.y >= bottom
        if visible || point.y >= bottom - 80 {
            startTracking(every: 0.06, toleranceRatio: 0.15)
        } else {
            startTracking(every: 0.20, toleranceRatio: 0.25)
        }
        if !overBar { suppressed = false }
        if hoveringScreen != screen {
            if visible { dismissShelf() }
            suppressed = false
            timer = HoverTiming()
            hoveringScreen = screen
        }
        let pressed = NSEvent.pressedMouseButtons != 0
        if pressed && overBar { suppressed = true }
        guard !suppressed, !menuOpen, !model.choosing, NSApp.modalWindow == nil else {
            if shelf.isVisible { dismissShelf() }
            timer = HoverTiming()
            return
        }
        let overShelf = shelf.isVisible && shelf.frame.insetBy(dx: -3, dy: -7).contains(point)
        let show = timer.update(visible: shelf.isVisible, overBar: overBar, overShelf: overShelf, pressed: pressed,
                                now: now)
        if !show {
            if shelf.isVisible { shelf.orderOut(nil); stats.showShelf(false) }
            return
        }
        if !shelf.isVisible {
            let items = (model.rows[.second] ?? []).filter(\.available)
            let required = items.reduce(52) { $0 + ($1.metric == nil ? 36 : 54) }
            let width = items.isEmpty ? 146 : min(geometry.frame.width - 24, CGFloat(required))
            stats.showShelf(true)
            let row = Shelf(items: items, stats: stats, width: width, ready: model.connected) { [weak self] item in
                guard let self else { return }
                if let metric = item?.metric, let content = shelf.contentView {
                    stats.showDetail(metric, in: content)
                    return
                }
                dismissShelf()
                if let item {
                    model.openMenu(item) { [weak self] in
                        self?.showHint(item, on: screen, bottom: bottom)
                    }
                    if model.exposed == nil { showOrganizer() }
                } else { showOrganizer() }
            }
            if let host = shelf.contentView as? ShelfHost<Shelf> {
                host.rootView = row
            } else {
                shelf.contentView = ShelfHost(rootView: row)
            }
            let x = min(max(geometry.frame.minX + 8, point.x - width / 2), geometry.frame.maxX - width - 8)
            shelf.setFrame(NSRect(x: x.rounded(), y: bottom - 49, width: width, height: 44), display: true)
            shelf.orderFrontRegardless()
        } else if overBar && (point.x < shelf.frame.minX - 30 || point.x > shelf.frame.maxX + 30) {
            let width = shelf.frame.width
            let x = min(max(geometry.frame.minX + 8, point.x - width / 2), geometry.frame.maxX - width - 8)
            shelf.setFrameOrigin(NSPoint(x: x.rounded(), y: bottom - 49))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.finish() { return .terminateNow }
        let warning = NSAlert()
        warning.messageText = "Sauce couldn't restore every icon"
        warning.informativeText = "Check access to Control Center, or turn the apps back on in System Settings → Menu Bar."
        warning.addButton(withTitle: "Check Access")
        warning.addButton(withTitle: "Quit Anyway")
        if warning.runModal() == .alertFirstButtonReturn {
            showOrganizer()
            model.accessPage = true
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopWaitingForMotion()
        poll?.invalidate()
        refreshTask?.cancel()
        stats.stop()
        NSStatusBar.system.removeStatusItem(status)
    }
}

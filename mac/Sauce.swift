import AppKit
import SwiftUI

struct Shelf: View {
    let items: [Item]
    let width: CGFloat
    let ready: Bool
    let open: (Item?) -> Void
    @State private var hovered: String?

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
                            Button { open(item) } label: {
                                Image(nsImage: item.icon).resizable().frame(width: 24, height: 24)
                                    .frame(width: 34, height: 34)
                                    .background(.primary.opacity(hovered == item.id ? 0.12 : 0), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.name)
                            .onHover { inside in hovered = inside ? item.id : nil }
                            .help(item.name)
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
    private let model = Organizer()
    private var status: NSStatusItem!
    private var window: NSWindow!
    private var shelf: NSPanel!
    private var poll: Timer?
    private var timer = HoverTiming()
    private var hoveringScreen: NSScreen?
    private var suppressed = false
    private var menuOpen = false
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
        main.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(.separator())
        main.addItem(withTitle: "Quit Sauce", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appMenu = NSMenuItem()
        appMenu.submenu = main
        menu.addItem(appMenu)
        NSApp.mainMenu = menu

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 596, height: 514),
                            styleMask: [.titled, .closable, .miniaturizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = panel
        window.title = "Sauce"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: OrganizerView(model: model))
        window.center()

        shelf = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        shelf.title = "Sauce Second Bar"
        shelf.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        shelf.isFloatingPanel = true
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
        let timer = Timer(timeInterval: 0.07, target: self, selector: #selector(track), userInfo: nil, repeats: true)
        timer.tolerance = 0.014
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
        if !model.connected {
            DispatchQueue.main.async { [weak self] in self?.showOrganizer() }
        }
    }

    @objc private func inventoryChanged() {
        guard model.connected else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled, !model.choosing, model.exposed == nil else { return }
            dismissShelf()
            model.refresh()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOrganizer()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard window?.isVisible == true, !model.choosing else { return }
        model.accessible = AXIsProcessTrusted()
    }

    @objc private func statusClicked() {
        dismissShelf()
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            guard let button = status.button else { return }
            let menu = NSMenu()
            menu.addItem(withTitle: "Organize Menu Bar…", action: #selector(showOrganizer), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Sauce", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menuOpen = true
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
            menuOpen = false
        } else {
            showOrganizer()
        }
    }

    @objc private func showOrganizer() {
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

    private func dismissShelf() {
        shelf?.orderOut(nil)
        timer = HoverTiming()
        suppressed = true
    }

    @objc private func track() {
        let point = NSEvent.mouseLocation
        let visible = shelf.isVisible
        guard let screen = NSScreen.screens.first(where: { HoverTiming.contains(point, in: $0.frame) }) else {
            if visible { dismissShelf() }
            return
        }
        let distance = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let bottom = screen.frame.maxY - distance
        let overBar = point.y >= bottom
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
                                now: ProcessInfo.processInfo.systemUptime)
        if !show {
            if shelf.isVisible { shelf.orderOut(nil) }
            return
        }
        if !shelf.isVisible {
            let items = (model.rows[.second] ?? []).filter { !$0.pids.isEmpty }
            let width = items.isEmpty ? 146 : min(screen.frame.width - 24, CGFloat(items.count * 36 + 52))
            let row = Shelf(items: items, width: width, ready: model.connected) { [weak self] item in
                guard let self else { return }
                dismissShelf()
                if let item {
                    model.openMenu(item)
                    if model.exposed == nil { showOrganizer() }
                } else { showOrganizer() }
            }
            shelf.contentView = NSHostingView(rootView: row)
            let x = min(max(screen.frame.minX + 8, point.x - width / 2), screen.frame.maxX - width - 8)
            shelf.setFrame(NSRect(x: x.rounded(), y: bottom - 49, width: width, height: 44), display: true)
            shelf.orderFrontRegardless()
        } else if overBar && (point.x < shelf.frame.minX - 30 || point.x > shelf.frame.maxX + 30) {
            let width = shelf.frame.width
            let x = min(max(screen.frame.minX + 8, point.x - width / 2), screen.frame.maxX - width - 8)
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
        poll?.invalidate()
        refreshTask?.cancel()
        NSStatusBar.system.removeStatusItem(status)
    }
}

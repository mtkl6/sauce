import AppKit
import SwiftUI

@main @MainActor
struct AppTests {
    static func main() async throws {
        try exerciseOrganizer()
        try await exerciseStats()
        try await exerciseStatsLifecycle()
    }

    static func exerciseStatsLifecycle() async throws {
        let suite = "sauce.lifecycle." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set(["battery": Widget.chart.rawValue], forKey: "Stats.widgets")
        let stats = Stats(defaults: settings)
        defer { stats.stop() }
        stats.setRefresh(.fast)
        stats.place(second: [.memory], hidden: [.cpu, .battery])
        stats.showShelf(true)
        for _ in 0..<50 {
            if stats.history[.memory] != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let first = stats.history[.memory]?.last else { throw CocoaError(.fileReadUnknown) }
        stats.showShelf(false)
        stats.showShelf(true)
        precondition(stats.shelfValues[.memory] != nil)
        try await Task.sleep(for: .seconds(3))
        precondition(stats.history[.memory]!.last!.time > first.time, "Shelf timer stopped on reopen")
        stats.showShelf(false)

        // Keep real samples from interleaving with the graph inputs.
        stats.pause(true)
        stats.place(second: [], hidden: [.cpu, .memory])
        let button = stats.items[[.battery]]!.button!
        for tick in 1...20 {
            stats.apply([.battery: Reading(value: 100)], to: [.battery], time: Double(tick), refreshButtons: true)
        }
        let image = button.image!
        stats.apply([.battery: Reading(value: 99)], to: [.battery], time: 21, refreshButtons: true)
        precondition(button.toolTip == "Battery  99%" && button.accessibilityLabel() == button.toolTip)
        precondition(image === button.image, "Unchanged graph bars should reuse the same image")

        stats.place(second: [], hidden: [.battery])
        var drags = 0
        stats.willDrag = { drags += 1 }
        stats.willOpen = { preconditionFailure("A drag must not suspend hover for a popover") }
        try dragGroupedMeters(stats)
        precondition(drags == 1 && stats.enabled == [.memory, .cpu, .battery])
        print("Passed second-bar sampling on reopen, graph labels and grouped menu bar drag.")
    }

    static func dragGroupedMeters(_ stats: Stats) throws {
        guard let button = stats.items[[.cpu, .memory]]?.button else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        // Use the real button and gesture recognizer even when the macOS bar is full.
        let frame = NSRect(x: -30000, y: -30000, width: 86, height: 22)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.contentView = button
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.layoutIfNeeded()
        let bounds = button.bounds
        let events: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp]
        for (i, type) in events.enumerated() {
            let point = NSPoint(x: bounds.width * [0.25, 0.4, 0.7, 0.75][i], y: bounds.midY)
            let event = NSEvent.mouseEvent(with: type, location: button.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + Double(i) * 0.03, windowNumber: window.windowNumber,
                context: nil, eventNumber: i + 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            NSApp.postEvent(event, atStart: false)
        }
        let end = Date(timeIntervalSinceNow: 0.3)
        while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
            if event.type == .leftMouseUp && event.window === window { break }
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    static func exerciseStats() async throws {
        let before = Totals(time: 100, received: 500, sent: 100)
        let after = Totals(time: 102.5, received: 1_000, sent: 350)
        let rate = after.rates(since: before)
        precondition(rate?.0 == 200 && rate?.1 == 100)
        precondition(after.rates(since: nil) == nil && after.rates(since: after) == nil)
        precondition(Totals(time: 110, received: 10, sent: 500).rates(since: after) == nil)
        precondition(Refresh.automatic.interval(battery: false, lowPower: false) == 10)
        precondition(Refresh.automatic.interval(battery: true, lowPower: false) == 20)
        precondition(Refresh.automatic.interval(battery: false, lowPower: true) == 30)
        precondition(Refresh.fast.interval(battery: true, lowPower: false) == 2)
        precondition(Refresh.slow.interval(battery: false, lowPower: true) == 15)
        let suite = "sauce.tests." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let stats = Stats(defaults: settings)
        precondition(stats.widgets.filter { $0.value != .off }.count == 3)
        stats.setRefresh(.slow)
        precondition(Stats(defaults: settings).refresh == .slow)
        settings.set(["power", "unknown", "power", "memory"], forKey: "Stats.order")
        let recovered = Stats(defaults: settings)
        precondition(Array(recovered.order.prefix(2)) == [.power, .memory])
        precondition(recovered.order.count == Metric.allCases.count && Set(recovered.order) == Set(Metric.allCases))
        let reader = Measurements()
        let metrics = Set(Metric.allCases)
        let initial = await reader.read(metrics, detail: nil)
        precondition(initial.readings[.cpu] == nil)
        precondition(initial.readings.values.allSatisfy { $0.processes.isEmpty && $0.details.isEmpty })
        try await Task.sleep(for: .milliseconds(500))
        let next = await reader.read(metrics, detail: .cpu)
        for key in [Metric.cpu, .memory, .disk] {
            guard let reading = next.readings[key] else { throw CocoaError(.fileReadUnknown) }
            precondition((0...100).contains(reading.value))
        }
        guard let cores = next.readings[.cpu]?.cores else { throw CocoaError(.fileReadUnknown) }
        precondition(!cores.isEmpty && cores.allSatisfy { (0...100).contains($0) })
        let ram = await reader.read([.memory], detail: .memory)
        precondition(ram.readings.count == 1 && ram.readings[.memory]?.details.isEmpty == false)
        let idle = await reader.read([], detail: nil)
        precondition(idle.readings.isEmpty)
        print("Passed meter intervals, resets, persisted refresh, live CPU, memory, disk and selective sampling.")
        print("Available readings:", next.readings.keys.map(\.name).sorted().joined(separator: ", "))
    }

    static func exerciseOrganizer() throws {
        let screen = NSRect(x: -1440, y: 120, width: 1440, height: 900)
        precondition(HoverTiming.contains(NSPoint(x: -1440, y: 1020), in: screen))
        precondition(!HoverTiming.contains(NSPoint(x: 0, y: 1020), in: screen))
        var dwell = HoverTiming()
        func sample(_ now: Double, visible: Bool = false, menu: Bool = false,
                    shelf: Bool = false, pressed: Bool = false) -> Bool {
            dwell.update(visible: visible, overBar: menu, overShelf: shelf, pressed: pressed, now: now)
        }
        precondition(!sample(0, menu: true))
        precondition(!sample(0.13))
        precondition(!sample(0.2, menu: true))
        precondition(sample(0.4, menu: true))
        precondition(sample(0.5, visible: true))
        precondition(sample(0.7, visible: true, shelf: true))
        precondition(sample(1.0, visible: true, shelf: true, pressed: true))
        precondition(sample(1.5, visible: true, shelf: true, pressed: true))
        precondition(sample(1.7, visible: true, shelf: true))
        precondition(sample(4.0, visible: true, shelf: true))
        precondition(sample(4.1, visible: true))
        precondition(!sample(4.5, visible: true))
        print("Passed dwell, crossing, press and release on the shelf, and dismissal.")

        // Use the preference service in an isolated directory and real bundle
        // metadata. No changes to the current user's Control Center settings.
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: folder) }
        let preferences = SaucePreferences()
        let domain = folder.appendingPathComponent("control")
        preferences.visibilityDomain = domain
        let defaults = UserDefaults(suiteName: folder.appendingPathComponent("settings").path)!
        let inventory = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), app.bundleURL != nil,
                  app.activationPolicy == .regular else { return nil }
            return id
        }
        let ids = Array(Set(inventory)).sorted()
        guard ids.count >= 2 else {
            print("No pair of running third-party apps available for the integration test.")
            throw CocoaError(.featureUnsupported)
        }
        var entries = [Any]()
        for id in ids {
            entries.append(["bundle": ["_0": id]])
            entries.append(["isAllowed": true])
        }
        let list = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        try (["trackedApplications": list] as NSDictionary).write(to: domain.appendingPathExtension("plist"))
        let model = Organizer(prefs: preferences, defaults: defaults)
        model.start()
        precondition(model.connected && !model.ordering)
        precondition(model.rows[.menu]?.count == ids.count)
        try exerciseDrag(model)
        try exerciseSetup(model, defaults: defaults)
        model.move(ids[0], to: .second)
        model.move(ids[1], to: .second, before: ids[0])
        precondition(model.rows[.second]?.map(\.id) == [ids[1], ids[0]])
        model.move(ids[1], to: .hidden)
        precondition(model.rows[.hidden]?.map(\.id) == [ids[1]])
        precondition(model.rows[.second]?.map(\.id) == [ids[0]])
        precondition(preferences.switches()?[ids[0]] == false)
        precondition(preferences.switches()?[ids[1]] == false)
        try exerciseShelf(model, preferences: preferences)
        precondition(model.finish())
        let restored = Organizer(prefs: preferences, defaults: defaults)
        restored.start()
        precondition(restored.rows[.second]?.map(\.id) == [ids[0]])
        precondition(restored.rows[.hidden]?.map(\.id) == [ids[1]])
        precondition(restored.finish())
        precondition(preferences.switches()?.values.allSatisfy { $0.boolValue } == true)
        print("Passed organizer moves, ordering without the optional folder, restore and saved placements.")
    }

    static func exerciseSetup(_ model: Organizer, defaults: UserDefaults) throws {
        let stats = Stats(defaults: defaults)
        defer { stats.stop() }
        precondition(model.needsSetup)
        let before = model.rows[.menu]!.map(\.id)
        model.setup = .welcome
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 596, height: 514),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: OrganizerView(model: model, stats: stats))
        panel.contentView = view
        panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func settle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            view.layoutSubtreeIfNeeded()
        }
        settle()
        func click(_ x: CGFloat = 514, _ y: CGFloat = 482) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: x, y: y), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            }
            settle()
        }
        click()
        precondition(model.setup == .access)
        click()
        precondition(model.setup == .stats)
        click(135, 142)
        precondition(stats.widgets[.cpu] == .off && Stats(defaults: defaults).widgets[.cpu] == .off)
        click()
        precondition(model.setup == .layout && model.rows[.menu]!.map(\.id) == before)
        click()
        precondition(model.setup == nil && !Organizer(defaults: defaults).needsSetup)
        print("Passed setup navigation, first-run stats selection, layout preservation and completion.")

        let savedWidgets = stats.widgets
        let savedRows = model.rows.mapValues { $0.map(\.id) }
        func replayFromSettings() {
            click(560, 32)
            precondition(model.accessPage)
            click(493, 88)
            precondition(model.setup == .welcome && !model.needsSetup)
        }
        replayFromSettings()
        click(540, 26) // Skip setup
        precondition(model.setup == nil && !model.accessPage)
        replayFromSettings()
        for step in [SetupStep.access, .stats, .layout] {
            click()
            precondition(model.setup == step)
        }
        click()
        precondition(model.setup == nil && !model.accessPage && !Organizer(defaults: defaults).needsSetup)
        precondition(stats.widgets == savedWidgets && Stats(defaults: defaults).widgets == savedWidgets)
        precondition(model.rows.mapValues { $0.map(\.id) } == savedRows)
        print("Passed Settings replay, skip, replay again and finish with saved stats and layout.")
    }

    static func exerciseShelf(_ model: Organizer, preferences: SaucePreferences) throws {
        let suite = "sauce.shelf-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = model.rows[.second]![0]
        let stats = Stats(defaults: defaults)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 142, height: 44),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        var opened = [String]()
        var hint = false
        let shelf = Shelf(items: [app, Metric.battery.tile], stats: stats, width: 142, ready: true) { item in
            opened.append(item?.id ?? "organizer")
            if let item, item.metric == nil, !AXIsProcessTrusted() {
                model.openMenu(item) { hint = true }
            }
        }
        let view = ShelfHost(rootView: shelf)
        panel.contentView = view
        panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        panel.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        view.layoutSubtreeIfNeeded()
        func click(_ x: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 22), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                precondition(view.acceptsFirstMouse(for: event))
                precondition(view.hitTest(event.locationInWindow)?.acceptsFirstMouse(for: event) == true)
                panel.sendEvent(event)
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        click(24)
        click(68)
        click(120)
        print("Shelf callbacks:", opened.count)
        precondition(opened == [app.id, Metric.battery.tileID, "organizer"])
        if !AXIsProcessTrusted() {
            precondition(hint && model.exposed == app.id && preferences.switches()?[app.id] == true)
            precondition(model.conceal() && preferences.switches()?[app.id] == false)
            print("Passed second-bar fallback, temporary reveal and rehide in isolated preferences.")
        }
        print("Passed clicks on a second-bar app, stat and settings.")
    }

    // Exercise the same hit testing and mouse handlers as the organizer,
    // using only this offscreen panel and the temporary preference domain.
    static func exerciseDrag(_ model: Organizer) throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 548, height: 350),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: AnyView(Arrangement(model: model)))
        panel.contentView = view
        panel.layoutIfNeeded()
        func settle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
            view.layoutSubtreeIfNeeded()
        }
        settle()
        let initial = model.rows[.menu]!.map(\.id)
        let first = initial[0], second = initial[1]
        var eventNumber = 0
        func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat, cancel: Bool = false) throws {
            func event(_ type: NSEvent.EventType, _ fraction: CGFloat) -> NSEvent {
                eventNumber += 1
                let point = NSPoint(x: x + (endX - x) * fraction, y: y + (endY - y) * fraction)
                return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: eventNumber, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            let down = event(.leftMouseDown, 0)
            guard let source = view.hitTest(down.locationInWindow) else { throw CocoaError(.validationMissingMandatoryProperty) }
            source.mouseDown(with: down)
            for step in 1...4 {
                source.mouseDragged(with: event(.leftMouseDragged, CGFloat(step) / 4))
                settle()
            }
            if cancel { source.cancelOperation(nil) }
            source.mouseUp(with: event(.leftMouseUp, 1))
            settle()
        }
        try drag(46, 60, 47, 61)
        try drag(46, 60, 46, 180, cancel: true)
        try drag(46, 60, -8, 180)
        precondition(model.rows[.menu]?.map(\.id) == initial)
        try drag(46, 60, 46, 180)
        precondition(model.rows[.second]?.map(\.id) == [first])
        try drag(46, 60, 200, 135)
        precondition(model.rows[.second]?.map(\.id) == [first, second])
        try drag(120, 180, 16, 180)
        precondition(model.rows[.second]?.map(\.id) == [second, first])
        try drag(46, 180, 46, 260)
        precondition(model.rows[.hidden]?.map(\.id) == [second])
        try drag(46, 300, 46, 65)
        try drag(46, 180, 46, 65)
        precondition(model.rows[.menu]?.map(\.id) == initial)
        print("Passed icon drags across all three rows, reordering, header drops, cancellation and small movements.")

        let suite = "sauce.drag-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = Stats(defaults: defaults)
        panel.setContentSize(NSSize(width: 548, height: 390))
        view.rootView = AnyView(StatsPreferences(stats: stats).frame(width: 548, height: 390, alignment: .top))
        settle()
        try drag(42, 21, 42, 105, cancel: true)
        try drag(42, 21, 42, 325)
        precondition(stats.order == Metric.allCases)
        try drag(42, 21, 42, 105)
        precondition(Array(stats.order.prefix(3)) == [.gpu, .memory, .cpu])
        precondition(Stats(defaults: defaults).order == stats.order)
        try drag(42, 105, 42, 21)
        precondition(stats.order == Metric.allCases)
        print("Passed Stats row drag, cancellation, outside drop, persistence and reverse drag.")
    }
}

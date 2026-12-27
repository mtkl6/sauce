import AppKit
import SwiftUI

@main @MainActor
struct AppTests {
    static func main() throws {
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
        model.move(ids[0], to: .second)
        model.move(ids[1], to: .second, before: ids[0])
        precondition(model.rows[.second]?.map(\.id) == [ids[1], ids[0]])
        model.move(ids[1], to: .hidden)
        precondition(model.rows[.hidden]?.map(\.id) == [ids[1]])
        precondition(model.rows[.second]?.map(\.id) == [ids[0]])
        precondition(preferences.switches()?[ids[0]] == false)
        precondition(preferences.switches()?[ids[1]] == false)
        precondition(model.finish())
        let restored = Organizer(prefs: preferences, defaults: defaults)
        restored.start()
        precondition(restored.rows[.second]?.map(\.id) == [ids[0]])
        precondition(restored.rows[.hidden]?.map(\.id) == [ids[1]])
        precondition(restored.finish())
        precondition(preferences.switches()?.values.allSatisfy { $0.boolValue } == true)
        print("Passed organizer moves, ordering without the optional folder, restore and saved placements.")
    }

    // Exercise the same hit testing and mouse handlers as the organizer,
    // using only this offscreen panel and the temporary preference domain.
    static func exerciseDrag(_ model: Organizer) throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 548, height: 350),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: Arrangement(model: model))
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
    }
}

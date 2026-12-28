import AppKit
import IOKit.ps
import SwiftUI

enum Widget: String, CaseIterable {
    case off = "Off", value = "Value", chart = "Graph"
}

enum Refresh: String, CaseIterable {
    case automatic = "Automatic", fast = "2 seconds", slow = "15 seconds"

    func interval(battery: Bool, lowPower: Bool) -> TimeInterval {
        switch self {
        case .automatic: return lowPower ? 30 : (battery ? 20 : 10)
        case .fast: return 2
        case .slow: return 15
        }
    }
}

// Keep the initial hit point even if AppKit coalesces several drag events.
// Command-drag remains the system gesture for moving the whole status item.
private final class MeterDrag: NSPanGestureRecognizer {
    private(set) var origin = NSPoint.zero

    override func mouseDown(with event: NSEvent) {
        origin = view?.convert(event.locationInWindow, from: nil) ?? .zero
        super.mouseDown(with: event)
        if event.modifierFlags.contains(.command) { state = .failed }
    }
}

struct HistoryPoint {
    let time: Double
    let value: Double
    let outgoing: Double?
    let incoming: Double?
}

@MainActor
final class Details: ObservableObject {
    @Published var reading: Reading?
    var history: [HistoryPoint] = []
    @Published var unavailable = false
}

@MainActor
final class Stats: NSObject, ObservableObject, NSPopoverDelegate {
    private static let labelAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 8, weight: .medium),
        .foregroundColor: NSColor.black
    ]
    private static let valueAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
        .foregroundColor: NSColor.black
    ]
    private static let netAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
        .foregroundColor: NSColor.black
    ]
    private static let chartLabelAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 8, weight: .bold),
        .foregroundColor: NSColor.black
    ]

    private let defaults: UserDefaults
    private var reader = Measurements()
    private var timer: Timer?
    private var generation = 0
    private var sleeping = false
    private var nextBackground = 0.0
    private var lastSampleTime = 0.0
    private var firstSample = true
    private var onBattery = false
    private var powerSourceRunLoop: CFRunLoopSource?
    private var lowPowerObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var backingScale: CGFloat = 2.0

    private(set) var items: [[Metric]: NSStatusItem] = [:]
    private var active: [Metric] = []
    private var secondary = Set<Metric>()
    private var hidden = Set<Metric>()
    private var shelfVisible = false
    @Published private(set) var shelfValues: [Metric: String] = [:]
    var layoutChanged: (() -> Void)?
    var enabled: [Metric] { order.filter { widgets[$0] != .off } }
    private var top: [Metric] { enabled.filter { !secondary.contains($0) && !hidden.contains($0) } }
    var sampled: Set<Metric> { Set(active).union(shelfVisible ? secondary : []) }
    private var images: [Metric: NSImage] = [:]
    private var captions: [Metric: String] = [:]
    private var displayed: [Metric: String] = [:]
    private var preview: [Metric]?
    private var recent: [Metric: Reading] = [:]
    private(set) var history: [Metric: [HistoryPoint]] = [:]
    private var popover: NSPopover?
    private var current: Metric?
    private var details: Details?
    var isOpen: Bool { current != nil }
    var willDrag: (() -> Void)?
    var willOpen: (() -> Void)?
    var didClose: (() -> Void)?
    var configure: (() -> Void)?
    @Published private(set) var widgets: [Metric: Widget] = [:]
    @Published private(set) var refresh: Refresh = .automatic
    @Published private(set) var grouped = true
    @Published private(set) var order: [Metric] = []

    private static func currentOnBattery() -> Bool {
        guard let source = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let kind = IOPSGetProvidingPowerSourceType(source)?.takeUnretainedValue() as String? else {
            return false
        }
        return kind != kIOPSACPowerValue
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        let names = defaults.stringArray(forKey: "Stats.order") ?? []
        var seen = Set<Metric>()
        order = (names.compactMap(Metric.init(rawValue:)) + Metric.allCases).filter { seen.insert($0).inserted }
        let saved = defaults.dictionary(forKey: "Stats.widgets") as? [String: String] ?? [:]
        for metric in Metric.allCases {
            let initial: Widget = [.cpu, .memory, .battery].contains(metric) ? .value : .off
            widgets[metric] = saved[metric.rawValue].flatMap(Widget.init) ?? initial
        }
        refresh = defaults.string(forKey: "Stats.refresh").flatMap(Refresh.init) ?? .automatic
        grouped = defaults.object(forKey: "Stats.grouped") as? Bool ?? true
        onBattery = Self.currentOnBattery()
        backingScale = max(2.0, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2.0)
        observeEnvironment()
    }

    deinit {
        if let source = powerSourceRunLoop {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let lowPowerObserver { NotificationCenter.default.removeObserver(lowPowerObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private func observeEnvironment() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let instance = Unmanaged<Stats>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { instance.powerEnvironmentChanged() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoop = source
        }
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.powerEnvironmentChanged() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let scale = max(2.0, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2.0)
                guard scale != self.backingScale else { return }
                self.backingScale = scale
                self.displayed.removeAll()
                self.drawButtons(force: true)
            }
        }
    }

    private func powerEnvironmentChanged() {
        onBattery = Self.currentOnBattery()
        guard !sleeping, !sampled.isEmpty, refresh == .automatic else { return }
        rescheduleForCurrentInterval()
    }

    private func rescheduleForCurrentInterval() {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = refresh.interval(battery: onBattery, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let target = lastSampleTime > 0 ? lastSampleTime + interval : now
        nextBackground = target
        if isOpen { return }
        let remaining = target - now
        if remaining <= 0.1 {
            resample()
        } else {
            schedule(after: remaining)
        }
    }

    func setWidget(_ style: Widget, for metric: Metric) {
        guard widgets[metric] != style else { return }
        widgets[metric] = style
        defaults.set(Dictionary(uniqueKeysWithValues: widgets.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: "Stats.widgets")
        if let layoutChanged { layoutChanged() } else { updateItems() }
    }

    func setRefresh(_ mode: Refresh) {
        guard refresh != mode else { return }
        refresh = mode
        defaults.set(mode.rawValue, forKey: "Stats.refresh")
        guard !sleeping, !sampled.isEmpty else { return }
        rescheduleForCurrentInterval()
    }

    func setGrouped(_ value: Bool) {
        grouped = value
        defaults.set(value, forKey: "Stats.grouped")
        if let layoutChanged { layoutChanged() } else { updateItems() }
    }

    func acceptOrder(_ ids: [String]) {
        let visible = ids.compactMap(Metric.fromTile)
        if grouped, let first = ids.firstIndex(where: { Metric.fromTile($0) != nil }),
           let last = ids.lastIndex(where: { Metric.fromTile($0) != nil }),
           last - first + 1 > visible.count {
            grouped = false
            defaults.set(false, forKey: "Stats.grouped")
        }
        var iterator = visible.makeIterator()
        let revised = order.map { visible.contains($0) ? (iterator.next() ?? $0) : $0 }
        if revised != order {
            order = revised
            defaults.set(order.map(\.rawValue), forKey: "Stats.order")
        }
    }

    func place(second: Set<Metric>, hidden: Set<Metric>, force: Bool = false) {
        let changed = self.secondary != second || self.hidden != hidden
        self.secondary = second
        self.hidden = hidden
        guard force || changed || active != top else { return }
        if changed { shelfValues = [:] }
        updateItems()
    }

    func showShelf(_ show: Bool) {
        guard shelfVisible != show else { return }
        shelfVisible = show
        guard !secondary.isEmpty else { return }
        if show {
            let now = ProcessInfo.processInfo.systemUptime
            var immediate: [Metric: String] = [:]
            var needsRefresh = false
            for metric in secondary {
                if let reading = recent[metric], let point = history[metric]?.last {
                    immediate[metric] = reading.display(metric)
                    // A recent top-bar sample says nothing about a hidden shelf.
                    if now - point.time >= 2 { needsRefresh = true }
                } else {
                    needsRefresh = true
                    if metric == .cpu || metric == .network { firstSample = true }
                }
            }
            if shelfValues != immediate { shelfValues = immediate }
            if needsRefresh { nextBackground = 0 }
            // Hiding the only visible meters cancels their timer. Keep the
            // original deadline when a quick reopen can use cached readings.
            if needsRefresh || active.isEmpty { resample() }
        } else {
            if !shelfValues.isEmpty { shelfValues = [:] }
            if active.isEmpty && !isOpen {
                timer?.invalidate()
                timer = nil
                generation += 1
            }
        }
    }

    func move(_ source: Metric, to destination: Metric) {
        guard grouped, source != destination, let index = order.firstIndex(of: source),
              let end = order.firstIndex(of: destination) else { return }
        var next = order
        next.remove(at: index)
        next.insert(source, at: end)
        order = next
        defaults.set(next.map(\.rawValue), forKey: "Stats.order")
        defer { layoutChanged?() }
        let visible = top
        guard visible != active else { return }
        // Keep the existing status item and its macOS position. A reorder
        // doesn't need to restart a reader or clear the chart history.
        if let item = items.removeValue(forKey: active) {
            items[visible] = item
            active = visible
            drawButtons(force: true)
        }
    }

    func updateItems() {
        close()
        preview = nil
        let visible = top
        let changed = visible != active
        if grouped, visible.count > 1, active.count > 1, changed,
           let group = items.first(where: { $0.key.count > 1 }) {
            items[group.key] = nil
            items[visible] = group.value
        }
        active = visible
        let groups = grouped && active.count > 1 ? [active] : active.map { [$0] }
        for (group, item) in items where !groups.contains(group) {
            NSStatusBar.system.removeStatusItem(item)
            items[group] = nil
        }
        for metric in Metric.allCases where widgets[metric] == .off || hidden.contains(metric) {
            recent[metric] = nil
            history[metric] = nil
            images[metric] = nil
            captions[metric] = nil
        }
        for group in groups.reversed() where items[group] == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "Sauce.Stats." + (group.count > 1 ? "group" : group[0].rawValue)
            item.button?.target = self
            item.button?.action = #selector(clicked(_:))
            if group.count > 1 {
                let drag = MeterDrag(target: self, action: #selector(dragged(_:)))
                drag.delaysPrimaryMouseButtonEvents = true
                item.button?.addGestureRecognizer(drag)
            }
            items[group] = item
        }
        displayed.removeAll()
        drawButtons(force: true)
        if changed { restart() }
    }

    func pause(_ paused: Bool) {
        sleeping = paused
        if paused { close() }
        restart()
    }

    func stop() {
        pause(true)
        if let source = powerSourceRunLoop {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoop = nil
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
            self.lowPowerObserver = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        for item in items.values { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
        active = []
    }

    // Only one read can be in flight. An old generation cannot rearm the
    // timer after the last widget disappears or the display goes to sleep.
    private func restart() {
        timer?.invalidate()
        timer = nil
        generation += 1
        guard !sleeping, !sampled.isEmpty else { return }
        reader = Measurements()
        firstSample = true
        nextBackground = 0
        lastSampleTime = 0
        sample()
    }

    private func schedule(after delay: Double) {
        timer?.invalidate()
        let timer = Timer(fireAt: Date(timeIntervalSinceNow: delay), interval: 0, target: self, selector: #selector(sample), userInfo: nil, repeats: false)
        let ratio = isOpen ? 0.08 : ((onBattery || ProcessInfo.processInfo.isLowPowerModeEnabled) ? 0.30 : 0.25)
        timer.tolerance = delay * ratio
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func sample() {
        let start = ProcessInfo.processInfo.systemUptime
        let fullTick = start >= nextBackground
        var requested = fullTick ? sampled : Set<Metric>()
        if let current { requested.insert(current) }
        guard !sleeping, !sampled.isEmpty else { return }
        guard !requested.isEmpty else {
            schedule(after: max(0.1, nextBackground - start))
            return
        }
        let metrics = requested
        let stamp = generation
        let batteryFlag = onBattery
        Task(priority: .utility) { [weak self, reader, current] in
            let sample = await reader.read(metrics, detail: current, knownOnBattery: batteryFlag)
            guard let self, stamp == self.generation else { return }
            self.apply(sample.readings, to: metrics, time: start, refreshButtons: fullTick)
            let interval = self.refresh.interval(battery: sample.onBattery, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
            let warmup = self.firstSample && (metrics.contains(.cpu) || metrics.contains(.network))
            if fullTick {
                self.lastSampleTime = start
                self.nextBackground = start + (warmup ? 1 : interval)
            }
            self.firstSample = false
            let detailDelay: TimeInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 3 : (sample.onBattery ? 2 : 1)
            self.schedule(after: self.isOpen ? detailDelay : (warmup ? 1 : interval))
        }
    }

    func apply(_ readings: [Metric: Reading], to metrics: Set<Metric>, time: Double, refreshButtons: Bool) {
        for metric in metrics {
            if shelfVisible && secondary.contains(metric) {
                let value = readings[metric]?.display(metric) ?? "–"
                if shelfValues[metric] != value { shelfValues[metric] = value }
            }
            if let reading = readings[metric] {
                recent[metric] = reading
                let point = HistoryPoint(time: time, value: reading.value, outgoing: reading.outgoing, incoming: reading.incoming)
                history[metric, default: []].append(point)
                if history[metric]!.count > 90 { history[metric]!.removeFirst() }
                if metric == current {
                    details?.history = history[metric] ?? []
                    details?.reading = reading
                    if details?.unavailable == true { details?.unavailable = false }
                }
            } else if !firstSample || (metric != .cpu && metric != .network) {
                recent[metric] = nil
                if metric == current {
                    details?.reading = nil
                    details?.unavailable = true
                }
            }
        }
        // macOS redraws the button for every Space. The popover has a
        // separate cadence and shouldn't trigger extra menu bar draws.
        if refreshButtons { drawButtons() }
    }

    private func drawButtons(force: Bool = false) {
        guard preview == nil else { return }
        for (group, item) in items {
            guard let button = item.button else { continue }
            var imageChanged = force
            var captionChanged = force
            for metric in group {
                let previous = captions[metric]
                if redraw(metric) { imageChanged = true }
                if captions[metric] != previous { captionChanged = true }
            }
            if captionChanged {
                let caption = group.compactMap { captions[$0] }.joined(separator: "   ·   ")
                button.toolTip = caption
                button.setAccessibilityLabel(caption)
            }
            if imageChanged { button.image = combinedImage(group) }
        }
    }

    private func rasterize(size: NSSize, draw: (NSRect) -> Void) -> NSImage {
        let scale = backingScale
        let pixelsW = max(1, Int((size.width * scale).rounded()))
        let pixelsH = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsW,
            pixelsHigh: pixelsH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(size: size)
            fallback.isTemplate = true
            return fallback
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.shouldAntialias = true
            draw(NSRect(origin: .zero, size: size))
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }

    private func combinedImage(_ group: [Metric], held: Metric? = nil) -> NSImage? {
        let parts = group.compactMap { images[$0] }
        guard parts.count > 1 else { return parts.first }
        let width = parts.reduce(CGFloat(-6)) { $0 + $1.size.width + 6 }
        return rasterize(size: NSSize(width: width, height: 22)) { _ in
            var x: CGFloat = 0
            for (metric, image) in zip(group, parts) {
                let opacity: CGFloat = held == nil || held == metric ? 1 : 0.45
                image.draw(at: NSPoint(x: x, y: 0), from: .zero, operation: .sourceOver, fraction: opacity)
                x += image.size.width + 6
            }
        }
    }

    @objc private func dragged(_ drag: MeterDrag) {
        guard let button = drag.view as? NSStatusBarButton,
              let (source, anchor) = target(in: active, bounds: button.bounds, x: drag.origin.x) else { return }
        let point = drag.location(in: button)
        if preview == nil && hypot(point.x - drag.origin.x, point.y - drag.origin.y) < 4 {
            if drag.state == .ended { toggle(source, anchor: anchor, sender: button) }
            return
        }
        let inside = button.bounds.insetBy(dx: -12, dy: -12).contains(point)
        let destination = inside ? target(in: active, bounds: button.bounds, x: point.x)?.0 : nil
        switch drag.state {
        case .began, .changed:
            if preview == nil { close(); willDrag?() }
            var next = active
            if let destination, let end = active.firstIndex(of: destination) {
                next.removeAll { $0 == source }
                next.insert(source, at: end)
            }
            guard next != preview else { return }
            preview = next
            button.image = combinedImage(next, held: source)
        case .ended, .cancelled, .failed:
            preview = nil
            if drag.state == .ended, let destination, destination != source {
                move(source, to: destination)
            } else { drawButtons(force: true) }
        default: break
        }
    }

    private func redraw(_ metric: Metric) -> Bool {
        guard let style = widgets[metric] else { return false }
        let reading = recent[metric]
        var title = reading?.display(metric) ?? "–"
        var secondary = ""
        if metric == .network, let up = reading?.outgoing {
            title = "↓ " + title
            secondary = "↑ " + Reading.bytes(up, base: 1000, compact: true)
        }
        if reading?.charging == true { secondary = "ϟ" }
        let points = history[metric] ?? []
        let graph = style == .chart && reading != nil
        var barHeights: [Int] = []
        let key: String
        if graph {
            let values = points.suffix(20)
            let scale = metric == .power || metric == .network ? max(1, values.map(\.value).max() ?? 1) : 100
            barHeights.reserveCapacity(values.count)
            var sig = "c:"
            for point in values.reversed() {
                let h = Int(max(1, min(18, 18 * point.value / scale)).rounded())
                barHeights.append(h)
                sig.append(Character(UnicodeScalar(48 + h)!))
            }
            key = sig
        } else {
            key = style.rawValue + title + secondary
        }
        // Distinct readings can have identical rounded graph bars.
        let unchanged = displayed[metric] == key
        if unchanged && !graph { return false }
        let caption = metric.name + "  " + (metric == .network ? secondary + "  " + title + " /s" : title)
        if captions[metric] != caption { captions[metric] = caption }
        if unchanged { return false }
        displayed[metric] = key
        let width: CGFloat = graph ? 44 : (metric == .network || metric == .power ? 44 : 32)
        let image = rasterize(size: NSSize(width: width, height: 22)) { rect in
            func line(_ value: String, _ y: CGFloat, _ attrs: [NSAttributedString.Key: Any]) {
                let text = NSAttributedString(string: value, attributes: attrs)
                text.draw(at: NSPoint(x: ((rect.width - text.size().width) / 2).rounded(), y: y))
            }
            if graph {
                NSColor.black.setFill()
                for (i, h) in barHeights.enumerated() {
                    NSRect(x: 42 - CGFloat(i * 2), y: 2, width: 1.5, height: CGFloat(h)).fill()
                }
                let text = NSAttributedString(string: metric.label, attributes: Self.chartLabelAttrs)
                NSRect(x: 0, y: 11, width: text.size().width + 2, height: 11).fill(using: .clear)
                text.draw(at: NSPoint(x: 0, y: 11))
            } else if metric == .network && !secondary.isEmpty {
                line(secondary, 10, Self.netAttrs)
                line(title, -1, Self.netAttrs)
            } else {
                line(metric.label + secondary, 12, Self.labelAttrs)
                line(title, -1, Self.valueAttrs)
            }
        }
        images[metric] = image
        return true
    }

    func target(in group: [Metric], bounds: NSRect, x: CGFloat) -> (Metric, NSRect)? {
        let widths = group.map { (images[$0]?.size.width ?? 0) + 6 }
        var left = bounds.midX - widths.reduce(0, +) / 2
        for (metric, width) in zip(group, widths) {
            let rect = NSRect(x: left, y: bounds.minY, width: width, height: bounds.height)
            if x < rect.maxX || metric == group.last { return (metric, rect) }
            left = rect.maxX
        }
        return nil
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let group = items.first(where: { $0.value.button === sender })?.key else { return }
        let position = sender.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
        guard let (metric, anchor) = target(in: group, bounds: sender.bounds, x: position.x) else { return }
        toggle(metric, anchor: anchor, sender: sender)
    }

    func showDetail(_ metric: Metric, in shelf: NSView) {
        guard secondary.contains(metric) else { return }
        let x = shelf.convert(shelf.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil).x
        toggle(metric, anchor: NSRect(x: x, y: 0, width: 1, height: shelf.bounds.height), sender: shelf)
    }

    private func toggle(_ metric: Metric, anchor: NSRect, sender: NSView) {
        let same = metric == current
        close()
        guard !same else { return }
        if sender is NSStatusBarButton { willOpen?() }
        let details = Details()
        details.history = history[metric] ?? []
        details.reading = recent[metric]
        let view = StatsPopup(metric: metric, details: details) { [weak self] in
            self?.close()
            self?.configure?()
        }
        let panel = NSPopover()
        panel.behavior = .transient
        panel.animates = false
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: view)
        panel.contentSize = NSSize(width: 296, height: metric.popupHeight)
        self.popover = panel
        self.details = details
        self.current = metric
        panel.show(relativeTo: anchor, of: sender, preferredEdge: .minY)
        if !panel.isShown { finishPopover() }
        else { resample() }
    }

    func close() {
        popover?.close()
        if current != nil { finishPopover() }
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover { finishPopover() }
    }

    private func finishPopover() {
        current = nil
        popover = nil
        details = nil
        didClose?()
        resample()
    }

    private func resample() {
        timer?.invalidate()
        generation += 1
        if !sleeping { sample() }
    }
}

import AppKit
import SwiftUI

enum Row: String, CaseIterable {
    case menu, second, hidden
    var name: String {
        switch self {
        case .menu: return "Menu bar"
        case .second: return "Second bar"
        case .hidden: return "Hidden"
        }
    }
    var symbol: String {
        switch self {
        case .menu: return "menubar.rectangle"
        case .second: return "rectangle.stack"
        case .hidden: return "eye.slash"
        }
    }
}

struct Item: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    let pids: [pid_t]
    var metric: Metric? { Metric.fromTile(id) }
    var available: Bool { metric != nil || !pids.isEmpty }
}

extension Metric {
    var tileID: String { "meter:" + rawValue }
    static func fromTile(_ id: String) -> Metric? {
        guard id.hasPrefix("meter:") else { return nil }
        return Metric(rawValue: String(id.dropFirst(6)))
    }

    var tile: Item {
        Item(id: tileID, name: name,
             icon: NSImage(systemSymbolName: symbol, accessibilityDescription: name) ?? Mark.image(34),
             pids: [])
    }
}

enum Grant: String, CaseIterable {
    case visibility = "group.com.apple.controlcenter"
    case order = "com.apple.MenuBar"
    var bookmark: String { "GrantedFolder." + rawValue }
    var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/\(rawValue)/Library/Preferences", isDirectory: true)
    }
}

@MainActor
final class Organizer: ObservableObject {
    @Published var rows: [Row: [Item]] = [:]
    @Published var connected = false
    @Published var ordering = false
    @Published var accessible = AXIsProcessTrusted()
    @Published var accessPage = true
    @Published var statsPage = false
    @Published var setup: SetupStep?
    @Published var notice: String? {
        didSet { waitingForIcon = false }
    }
    private(set) var waitingForIcon = false
    @Published var choosing = false
    @Published private(set) var exposed: String?
    private let prefs: SaucePreferences
    private let manager: SauceManager
    private let stats: Stats?
    private let defaults: UserDefaults
    private struct CachedApp {
        let url: URL?
        let name: String
        let icon: NSImage
    }
    private var grants: [Grant: URL] = [:]
    private var appCache: [String: CachedApp] = [:]
    private var rehide: Task<Void, Never>?
    private var generation = 0

    init(prefs: SaucePreferences = SaucePreferences(), defaults: UserDefaults = .standard, stats: Stats? = nil) {
        self.prefs = prefs
        self.stats = stats
        self.defaults = defaults
        self.manager = SauceManager(preferences: prefs, defaults: defaults)
        stats?.layoutChanged = { [weak self] in self?.refresh(updateStats: true) }
    }

    var needsSetup: Bool { !defaults.bool(forKey: "FinishedSetup") }

    func finishSetup() {
        defaults.set(true, forKey: "FinishedSetup")
        setup = nil
        notice = nil
        accessPage = !connected
    }

    func start() {
        for grant in Grant.allCases {
            guard let data = defaults.data(forKey: grant.bookmark) else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            _ = connect(grant, url, save: stale)
        }
        refresh(resume: true)
        accessPage = !connected
    }

    private func connect(_ grant: Grant, _ folder: URL, save: Bool) -> Bool {
        guard folder.isFileURL, folder.standardizedFileURL.path == grant.folder.standardizedFileURL.path else {
            notice = "Select the Preferences folder inside \(grant.rawValue)."
            return false
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        let domain = folder.appendingPathComponent(grant.rawValue, isDirectory: false)
        let valid: Bool
        switch grant {
        case .visibility:
            prefs.visibilityDomain = domain
            valid = prefs.switches() != nil
            if !valid { prefs.visibilityDomain = nil }
        case .order:
            prefs.orderDomain = domain
            valid = prefs.positions() != nil
            if !valid { prefs.orderDomain = nil }
        }
        guard valid else {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            notice = "Sauce couldn't read \(grant.rawValue).plist. Check that you chose the suggested folder."
            return false
        }
        grants[grant]?.stopAccessingSecurityScopedResource()
        grants[grant] = scoped ? folder : nil
        if save {
            do {
                let data = try folder.bookmarkData(options: .withSecurityScope,
                                                   includingResourceValuesForKeys: nil, relativeTo: nil)
                defaults.set(data, forKey: grant.bookmark)
            } catch {
                notice = "Access works for this session. Choose the folder again after relaunching."
            }
        }
        return true
    }

    func choose(_ grant: Grant) {
        guard !choosing else { return }
        notice = nil
        choosing = true
        defer { choosing = false }
        let panel = NSOpenPanel()
        panel.title = grant == .visibility ? "Allow Sauce to manage app visibility" : "Allow Sauce to reorder apps"
        panel.message = "Choose this Preferences folder for \(grant.rawValue). Sauce only uses \(grant.rawValue).plist."
        panel.prompt = "Allow Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = grant.folder
        guard panel.runModal() == .OK, let url = panel.url, connect(grant, url, save: true) else { return }
        refresh(resume: grant == .visibility)
    }

    func requestAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        accessible = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        if !accessible, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func registerMeters(statPositions slots: [String: NSNumber]) {
        guard let stats else { return }
        let assigned = defaults.dictionary(forKey: "SauceLayout")
        let away = Set((assigned?["second"] as? [String] ?? []) + (assigned?["hidden"] as? [String] ?? []))
        let grouped = stats.grouped && stats.enabled.filter { !away.contains($0.tileID) }.count > 1
        manager.groupedMeters = grouped
        var meters: [String: NSNumber] = [:]
        for (index, metric) in stats.enabled.enumerated() {
            let slot = slots[grouped ? "group" : metric.rawValue]?.doubleValue ?? 10_000
            // Members of a single status item share its macOS position.
            meters[metric.tileID] = NSNumber(value: slot - Double(index) * 0.001)
        }
        manager.meters = meters
    }

    private func resolveApp(_ id: String, running apps: [NSRunningApplication],
                            workspace: NSWorkspace, fs: FileManager) -> CachedApp? {
        if let app = apps.first {
            let url = app.bundleURL
            let name = app.localizedName ?? url?.deletingPathExtension().lastPathComponent ?? id
            if let cached = appCache[id], cached.url == url && cached.name == name {
                return cached
            }
            let icon = app.icon ?? url.map { workspace.icon(forFile: $0.path) }
                ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: name)!
            let entry = CachedApp(url: url, name: name, icon: icon)
            appCache[id] = entry
            return entry
        }
        if let cached = appCache[id], let url = cached.url, fs.fileExists(atPath: url.path) {
            return cached
        }
        guard let url = workspace.urlForApplication(withBundleIdentifier: id) else {
            appCache.removeValue(forKey: id)
            return nil
        }
        let name = url.deletingPathExtension().lastPathComponent
        let icon = workspace.icon(forFile: url.path)
        let entry = CachedApp(url: url, name: name, icon: icon)
        appCache[id] = entry
        return entry
    }

    private static func sameRows(_ lhs: [Row: [Item]], _ rhs: [Row: [Item]]) -> Bool {
        for row in Row.allCases {
            let a = lhs[row] ?? []
            let b = rhs[row] ?? []
            guard a.count == b.count else { return false }
            for i in a.indices {
                if a[i].id != b[i].id || a[i].name != b[i].name || a[i].pids != b[i].pids {
                    return false
                }
            }
        }
        return true
    }

    func refresh(resume: Bool = false, updateStats: Bool = false) {
        let isAccessible = AXIsProcessTrusted()
        if accessible != isAccessible { accessible = isAccessible }
        let workspace = NSWorkspace.shared
        let fs = FileManager.default
        let visibility = prefs.visibilitySnapshot()
        let orderTable = prefs.orderTable()
        let flags = visibility?.switches
        let related = visibility?.relatedBundles ?? [:]
        let running = Dictionary(grouping: workspace.runningApplications.filter { !$0.isTerminated },
                                 by: { $0.bundleIdentifier ?? "" })
        let tracked = Set(flags?.keys.map { $0 } ?? [])
        // MenuBarAgent may key a status item by its helper or executable,
        // while Control Center stores the parent bundle ID. Never guess
        // when two apps share a name or it is itself a tracked bundle.
        var candidates: [String: Set<String>] = [:]
        var processes: [String: [NSRunningApplication]] = [:]
        for id in tracked {
            let keys = [id] + (related[id] ?? [])
            let apps = keys.flatMap { running[$0] ?? [] }
            processes[id] = apps
            let aliases = (related[id] ?? []) + apps.compactMap { $0.executableURL?.lastPathComponent }
            for alias in aliases where !tracked.contains(alias) {
                candidates[alias, default: []].insert(id)
            }
        }
        prefs.owners = candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
        let positions = prefs.positions(fromOrderTable: orderTable)
        let isOrdering = positions != nil
        if ordering != isOrdering { ordering = isOrdering }
        registerMeters(statPositions: prefs.statPositions(fromOrderTable: orderTable))
        guard prefs.visibilityDomain != nil, let flags,
              (resume ? manager.resume(withSwitches: flags, positions: positions)
                      : manager.refresh(withSwitches: flags, positions: positions)),
              let layout = manager.layout else {
            stats?.place(second: [], hidden: [], force: updateStats)
            connected = false
            accessPage = true
            if !rows.isEmpty { rows = [:] }
            if prefs.visibilityDomain != nil { notice = "Couldn't read the visibility settings. Please reconnect the folder." }
            return
        }
        if !connected { connected = true }
        var next: [Row: [Item]] = [:]
        for row in Row.allCases {
            for id in layout[row.rawValue] ?? [] {
                if let metric = Metric.fromTile(id) {
                    if manager.meters[id] != nil { next[row, default: []].append(metric.tile) }
                    continue
                }
                guard flags[id] != nil else { continue }
                let apps = processes[id] ?? []
                guard let resolved = resolveApp(id, running: apps, workspace: workspace, fs: fs) else { continue }
                let item = Item(id: id, name: resolved.name, icon: resolved.icon, pids: apps.map(\.processIdentifier))
                next[row, default: []].append(item)
            }
        }
        if appCache.count > flags.count {
            appCache = appCache.filter { flags[$0.key] != nil }
        }
        if !Self.sameRows(rows, next) { rows = next }
        stats?.place(second: Set((next[.second] ?? []).compactMap(\.metric)),
                     hidden: Set((next[.hidden] ?? []).compactMap(\.metric)), force: updateStats)
    }

    func move(_ id: String, to row: Row, before: String = "") {
        notice = nil
        guard id != before, conceal() else { return }
        let onMain = rows[.menu]?.contains { $0.id == id } == true
        if onMain && row == .menu && !ordering {
            accessPage = true
            notice = "Choose the menu bar folder to reorder icons, or hold ⌘ and drag in the macOS bar."
            return
        }
        let anchor = row == .hidden || (row == .menu && !ordering) ? "" : before
        if !manager.moveApp(id, to: row.rawValue, before: anchor) {
            notice = "Couldn’t save the move. Refresh the organizer and check folder access."
        } else if manager.placedMeters, let menu = manager.layout?["menu"] {
            stats?.acceptOrder(menu)
        }
        if notice == nil, row == .menu, ordering, Metric.fromTile(id) == nil, prefs.positions()?[id] == nil {
            notice = "Position saved. Sauce will apply it when this app registers a menu bar icon."
            waitingForIcon = true
        }
        refresh(updateStats: manager.placedMeters)
    }

    // Only the app the user clicked is shown. Without Accessibility its real
    // status item stays clickable for a short time and then returns here.
    func openMenu(_ item: Item, fallback: @escaping () -> Void) {
        guard item.metric == nil, item.available, rows[.second]?.contains(where: { $0.id == item.id }) == true else {
            notice = "This menu is no longer available."
            return
        }
        guard conceal() else { return }
        guard prefs.applySwitches([item.id: NSNumber(value: true)]) else {
            notice = "Couldn't reveal \(item.name). Check folder access."
            return
        }
        exposed = item.id
        accessible = AXIsProcessTrusted()
        let token = generation
        rehide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, self?.generation == token else { return }
            _ = self?.conceal()
        }
        guard accessible else { fallback(); return }
        Task { [weak self] in
            for wait in [120, 180, 300, 450, 650] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard self?.generation == token else { return }
                let success = await Task.detached(priority: .userInitiated) { [pids = item.pids] in
                    MenuAction.press(pids)
                }.value
                if success { return }
            }
            if self?.generation == token { fallback() }
        }
    }

    @discardableResult
    func conceal() -> Bool {
        guard let id = exposed else { return true }
        generation += 1
        rehide?.cancel()
        if !prefs.applySwitches([id: NSNumber(value: false)]) {
            notice = "Couldn't hide the temporarily shown app. Reconnect Control Center."
            return false
        }
        exposed = nil
        return true
    }

    func finish() -> Bool {
        let closed = conceal()
        return manager.restore() && closed
    }
}

private enum MenuAction {
    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func press(_ pids: [pid_t]) -> Bool {
        guard !pids.isEmpty else { return false }
        // Some apps still expose AXExtrasMenuBar on their own process.
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            guard let value = attribute(app, kAXExtrasMenuBarAttribute),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            let bar = value as! AXUIElement
            for item in attribute(bar, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if invoke(item) { return true }
            }
        }
        // In macOS 27 the main tree is hosted by MenuBarAgent. Only press a
        // menu item belonging to one of this app's known processes.
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return false }
        let root = AXUIElementCreateApplication(agent.processIdentifier)
        var queue = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let extras = attribute(root, kAXExtrasMenuBarAttribute), CFGetTypeID(extras) == AXUIElementGetTypeID() {
            queue.insert(extras as! AXUIElement, at: 0)
        }
        let pidSet = Set(pids)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        var index = 0
        while index < queue.count && index < 600 && ProcessInfo.processInfo.systemUptime < deadline {
            let node = queue[index]
            index += 1
            var owner: pid_t = 0
            guard AXUIElementGetPid(node, &owner) == .success else { continue }
            if pidSet.contains(owner) {
                if invoke(node) { return true }
            } else if owner != agent.processIdentifier { continue }
            if let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] { queue += children }
        }
        return false
    }

    private static func invoke(_ node: AXUIElement) -> Bool {
        guard let role = attribute(node, kAXRoleAttribute) as? String,
              role == kAXMenuBarItemRole || role == kAXButtonRole || role == kAXGroupRole else { return false }
        AXUIElementSetMessagingTimeout(node, 0.75)
        let result = AXUIElementPerformAction(node, kAXPressAction as CFString)
        if result == .actionUnsupported {
            let menu = AXUIElementPerformAction(node, kAXShowMenuAction as CFString)
            return menu == .success || menu == .cannotComplete
        }
        // A tracking menu can keep the remote thread busy. A retry would close it.
        return result == .success || result == .cannotComplete
    }
}

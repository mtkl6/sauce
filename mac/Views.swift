import SwiftUI

let sauceColor = Color(red: 0.9, green: 0.23, blue: 0.115)
private let pitch: CGFloat = 74

struct OrganizerView: View {
    @ObservedObject var model: Organizer
    let stats: Stats

    var body: some View {
        if let step = model.setup {
            SetupView(model: model, stats: stats, step: step)
        } else {
            organizer
        }
    }

    private var organizer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: Mark.image(48))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sauce").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text(model.statsPage ? "Drag grouped stats to reorder. Click for details." :
                         model.accessPage ? "Settings" : "Drag apps and stats between rows or along a row.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.notice = nil
                    model.statsPage.toggle()
                } label: {
                    Label(model.statsPage ? "Back" : "Stats",
                          systemImage: model.statsPage ? "chevron.left" : "chart.xyaxis.line")
                }
                if model.connected && !model.statsPage {
                    Button {
                        model.notice = nil
                        model.refresh()
                        if model.connected { model.accessPage.toggle() }
                    } label: {
                        Image(systemName: model.accessPage ? "chevron.left" : "gearshape")
                            .font(.system(size: 15)).frame(width: 23, height: 23)
                    }
                    .buttonStyle(.borderless)
                    .help(model.accessPage ? "Back to organizer" : "Settings")
                    .accessibilityLabel(model.accessPage ? "Back to organizer" : "Settings")
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 18)
            if model.statsPage {
                StatsPreferences(stats: stats).padding(.horizontal, 24)
            } else if model.accessPage {
                AccessView(model: model)
            } else {
                Arrangement(model: model).padding(.horizontal, 24)
            }
            Spacer(minLength: 10)
            if let message = model.notice {
                HStack(spacing: 8) {
                    Image(systemName: model.waitingForIcon ? "clock" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.waitingForIcon ? Color.secondary : .orange)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                }.padding(.horizontal, 24).padding(.bottom, 10)
            }
            Divider()
            HStack(spacing: 12) {
                if model.accessPage && !model.statsPage {
                    Button("Quit Sauce") { NSApp.terminate(nil) }.buttonStyle(.borderless)
                    Spacer()
                    Button("Check for Updates…") { Updates.check() }.buttonStyle(.borderless)
                    Button("Open organizer") {
                        model.notice = nil
                        model.refresh()
                        if model.connected { model.accessPage = false }
                    }
                    .buttonStyle(.borderedProminent).tint(sauceColor)
                    .keyboardShortcut(.defaultAction).disabled(!model.connected)
                } else {
                    LoginOption()
                    Spacer()
                    if !model.statsPage {
                        Button {
                            model.notice = nil
                            model.refresh()
                        } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("Refresh apps").accessibilityLabel("Refresh apps")
                            .keyboardShortcut("r")
                    }
                    Button("Quit Sauce") { NSApp.terminate(nil) }.buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 24).frame(height: 52)
        }
        .padding(.top, 8)
        .frame(width: 596, height: 514)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct AccessView: View {
    @ObservedObject var model: Organizer

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Choose where apps appear").font(.system(size: 18, weight: .semibold))
                Spacer()
                if model.setup == nil {
                    Button {
                        model.notice = nil
                        model.setup = .welcome
                    } label: {
                        Label("Replay Onboarding", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(model.choosing)
                }
            }
            Text("Keep apps in the menu bar, put them in a second row that appears on hover, or hide them from both. Start by allowing access to Control Center.")
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                accessRow("switch.2", "Show and hide apps", "Choose the Control Center preferences folder.",
                          model.connected, "Choose folder…") { model.choose(.visibility) }
                Divider().padding(.leading, 56)
                accessRow("arrow.left.arrow.right", "Reorder the menu bar", "Choose the Menu Bar preferences folder.",
                          model.ordering, "Choose folder…") { model.choose(.order) }
                Divider().padding(.leading, 56)
                accessRow("cursorarrow.click.2", "Open menus directly", "Allow Sauce in Device Control and Data Access.",
                          model.accessible, "Allow…") { model.requestAccessibility() }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.08), lineWidth: 1))
            if !model.accessible && model.connected {
                HStack(spacing: 12) {
                    Text("Already enabled? Remove Sauce with − in System Settings, then use + to add this copy again.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            } else {
                Text("For each folder, confirm the location that Sauce opens. You can skip the last two steps.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 24)
    }

    private func accessRow(_ symbol: String, _ title: String, _ detail: String,
                           _ ready: Bool, _ actionName: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                .foregroundStyle(sauceColor).frame(width: 30, height: 30)
                .background(sauceColor.opacity(0.095), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if ready {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.system(size: 12, weight: .medium))
            } else {
                Button(actionName, action: action).disabled(model.choosing)
                    .accessibilityLabel(title + ", " + actionName)
            }
        }.frame(height: 68).padding(.horizontal, 15)
    }
}

private struct HeldIcon {
    let item: Item
    let point: CGPoint
}

struct DropPosition: Equatable {
    let row: Row
    let index: Int

    static func locate(_ point: CGPoint, frames: [Row: CGRect], origins: [Row: CGFloat],
                       rows: [Row: [Item]]) -> DropPosition? {
        guard let row = Row.allCases.first(where: { frames[$0]?.contains(point) == true }),
              let origin = origins[row] else { return nil }
        let count = rows[row]?.count ?? 0
        let slot = row == .hidden ? count : Int(((point.x - origin - 9) / pitch).rounded())
        return DropPosition(row: row, index: min(count, max(0, slot)))
    }

    @MainActor func place(_ id: String, in model: Organizer) {
        let items = model.rows[row] ?? []
        guard index <= items.count else { return }
        if let source = items.firstIndex(where: { $0.id == id }),
           row == .hidden || index == source || index == source + 1 { return }
        model.move(id, to: row, before: index == items.count ? "" : items[index].id)
    }
}

struct Arrangement: View {
    @ObservedObject var model: Organizer
    @State private var held: HeldIcon?
    @State private var frames: [Row: CGRect] = [:]
    @State private var origins: [Row: CGFloat] = [:]
    @State private var scroll = Dictionary(uniqueKeysWithValues: Row.allCases.map { ($0, ScrollPosition(edge: .leading)) })
    private let space = "SauceRows"

    private func target(_ point: CGPoint) -> DropPosition? {
        DropPosition.locate(point, frames: frames, origins: origins, rows: model.rows)
    }

    var body: some View {
        let drop = held.flatMap { target($0.point) }
        VStack(spacing: 10) {
            ForEach(Row.allCases, id: \.self) { row in
                lane(row, insertion: drop?.row == row ? drop?.index : nil)
            }
        }
        .coordinateSpace(name: space)
        .overlay(alignment: .topLeading) {
            if let held {
                tileIcon(held.item, size: 42)
                    .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
                    .position(held.point)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func detail(_ row: Row) -> String {
        switch row {
        case .menu: return "Always visible"
        case .second: return "Hover over the menu bar"
        case .hidden: return "Only shown here"
        }
    }

    private func edge(_ row: Row) -> Int {
        guard let point = held?.point, let frame = frames[row], frame.contains(point) else { return 0 }
        if point.x > frame.maxX - 36 { return 1 }
        if point.x < frame.minX + 36 { return -1 }
        return 0
    }

    private func lane(_ row: Row, insertion: Int?) -> some View {
        let items = model.rows[row] ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: row.symbol).foregroundStyle(row == .second ? sauceColor : .secondary)
                Text(row.name).fontWeight(.semibold)
                Text(String(items.count)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Text(detail(row)).foregroundStyle(.secondary).font(.system(size: 12))
            }.padding(.horizontal, 15).frame(height: 36)
            GeometryReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 0) {
                        ForEach(items) { item in tile(item, row: row, items: items) }
                        if items.isEmpty {
                            Text("Drop apps or stats here").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(minWidth: proxy.size.width, minHeight: 65, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minX } action: {
                        origins[row] = $0
                    }
                    .overlay(alignment: .leading) {
                        if let insertion, row != .hidden && !items.isEmpty {
                            Capsule().fill(sauceColor).frame(width: 3, height: 44)
                                .offset(x: 8 + CGFloat(insertion) * pitch)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .scrollPosition(Binding(get: { scroll[row]! }, set: { scroll[row] = $0 }))
                .task(id: edge(row)) {
                    let direction = edge(row)
                    guard direction != 0 else { return }
                    let limit = max(0, CGFloat(items.count) * pitch + 18 - proxy.size.width)
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                        guard let left = origins[row], let frame = frames[row] else { return }
                        let offset = frame.minX - left
                        let next = min(limit, max(0, offset + CGFloat(direction) * 18))
                        if abs(next - offset) < 0.5 { return }
                        scroll[row]?.scrollTo(x: next)
                    }
                }
            }
        }
        .frame(height: 110)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).fill(sauceColor.opacity(insertion == nil ? 0 : 0.075))
            .allowsHitTesting(false))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(insertion == nil ? Color.primary.opacity(0.08) : sauceColor, lineWidth: insertion == nil ? 1 : 2)
            .allowsHitTesting(false))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames[row] = $0 }
    }

    @ViewBuilder private func tileIcon(_ item: Item, size: CGFloat) -> some View {
        if let metric = item.metric {
            Image(systemName: metric.symbol)
                .font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size * 0.84, height: size * 0.84)
                .background(metric.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.21))
                .frame(width: size, height: size)
        } else {
            Image(nsImage: item.icon).resizable().frame(width: size, height: size)
        }
    }

    private func tile(_ item: Item, row: Row, items: [Item]) -> some View {
        VStack(spacing: 3) {
            tileIcon(item, size: 34)
                .opacity(item.available ? 1 : 0.5)
            Text(item.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 3).frame(width: pitch, height: 61)
        .modifier(TileHoverBackground())
        .opacity(held?.item.id == item.id ? 0.25 : 1)
        .contentShape(Rectangle())
        .help(item.name + (item.available ? "" : " • Not running"))
        .overlay {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .named(space)).origin
                GrabArea { point, finished in
                    let position = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                    if finished {
                        held = nil
                        target(position)?.place(item.id, in: model)
                    } else {
                        held = HeldIcon(item: item, point: position)
                    }
                } cancel: {
                    held = nil
                }
            }
        }
        .contextMenu { options(item, row: row, items: items) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
        .accessibilityActions { options(item, row: row, items: items) }
    }

    @ViewBuilder private func options(_ item: Item, row: Row, items: [Item]) -> some View {
        ForEach(Row.allCases.filter { $0 != row }, id: \.self) { destination in
            Button("Move to \(destination.name.lowercased())") { model.move(item.id, to: destination) }
        }
        if row != .hidden, let index = items.firstIndex(where: { $0.id == item.id }) {
            if index > 0 {
                Button("Move left") { model.move(item.id, to: row, before: items[index - 1].id) }
            }
            if index + 1 < items.count {
                Button("Move right") {
                    model.move(item.id, to: row, before: index + 2 < items.count ? items[index + 2].id : "")
                }
            }
        }
    }
}

private struct TileHoverBackground: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 10))
            .onHover { hovered = $0 }
    }
}

// Keep the mouse sequence in the originating view, even after the pointer
// crosses the scroll view's bounds. No pasteboard or drag session is needed.
struct GrabArea: NSViewRepresentable {
    let update: (CGPoint, Bool) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.update = update
        view.cancel = cancel
    }

    final class Handle: NSView {
        var update: ((CGPoint, Bool) -> Void)?
        var cancel: (() -> Void)?
        private var start: NSPoint?
        private var moving = false
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = event.locationInWindow
            guard moving || hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            moving = true
            if window?.isVisible == true { NSCursor.closedHand.set() }
            update?(convert(point, from: nil), false)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            guard moving else { return }
            moving = false
            if window?.isVisible == true { NSCursor.arrow.set() }
            update?(convert(event.locationInWindow, from: nil), true)
        }

        override func cancelOperation(_ sender: Any?) {
            start = nil
            if moving {
                moving = false
                if window?.isVisible == true { NSCursor.arrow.set() }
                cancel?()
            }
        }
    }
}

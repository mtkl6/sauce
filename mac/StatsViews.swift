import SwiftUI
import ServiceManagement

struct LoginOption: View {
    @State private var status = SMAppService.mainApp.status
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Launch at Login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { enabled in
                    busy = true
                    Task { @MainActor in
                        defer { status = SMAppService.mainApp.status; busy = false }
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try await SMAppService.mainApp.unregister() }
                        } catch { failure = error.localizedDescription }
                    }
                }
            )).toggleStyle(.checkbox).disabled(busy)
            if status == .requiresApproval {
                Button("Approve in Settings…") { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.link)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
        .alert("Couldn't update Launch at Login", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}

extension Metric {
    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "square.3.layers.3d"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "arrow.up.arrow.down"
        case .battery: return "battery.75percent"
        case .power: return "bolt.fill"
        }
    }

    var tint: Color {
        switch self {
        case .cpu: return .blue
        case .gpu: return .purple
        case .memory: return .indigo
        case .disk: return .teal
        case .network: return .blue
        case .battery: return .green
        case .power: return .orange
        }
    }

    var popupHeight: CGFloat {
        switch self {
        case .cpu: return 536
        case .gpu, .network: return 332
        case .memory: return 526
        case .disk: return 506
        case .battery: return 462
        case .power: return 358
        }
    }
}

struct StatsPreferences: View {
    @ObservedObject var stats: Stats
    @State private var held: Metric?
    @State private var drop: Metric?
    private let rowHeight: CGFloat = 42

    private func dragHandle(_ metric: Metric) -> some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named("StatRows")).minY
            GrabArea { point, finished in
                let y = point.y + origin
                let index = Int(floor(y / rowHeight))
                let valid = stats.order.indices.contains(index) && (-8...548).contains(point.x)
                let target = valid ? stats.order[index] : nil
                if finished {
                    if let target { stats.move(metric, to: target) }
                    held = nil
                    drop = nil
                } else {
                    held = metric
                    drop = target
                }
            } cancel: {
                held = nil
                drop = nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                ForEach(stats.order) { metric in
                    HStack(spacing: 12) {
                        HStack(spacing: 10) {
                            if stats.grouped {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).font(.caption)
                            }
                            Image(systemName: metric.symbol)
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(metric.tint.gradient, in: RoundedRectangle(cornerRadius: 7))
                            Text(metric.name).fontWeight(.medium)
                            Spacer()
                        }
                        .frame(maxHeight: .infinity)
                        .opacity(metric == held ? 0.45 : 1)
                        .overlay { if stats.grouped { dragHandle(metric) } }
                        Picker(metric.name, selection: Binding(
                            get: { stats.widgets[metric] ?? .off },
                            set: { stats.setWidget($0, for: metric) }
                        )) {
                            ForEach(Widget.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(width: 205)
                    }
                    .padding(.horizontal, 14).frame(height: rowHeight)
                    .background(Color.accentColor.opacity(drop == metric ? 0.13 : 0))
                    .overlay(alignment: .bottom) {
                        if metric != stats.order.last { Divider().padding(.leading, stats.grouped ? 72 : 52) }
                    }
                }
            }
            .coordinateSpace(name: "StatRows")
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .background(.background, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.08)))
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Refresh interval").fontWeight(.medium)
                    Text(stats.refresh == .automatic
                         ? "10s plugged in, 20s on battery, 30s in Low Power Mode."
                         : "Updates pause when the display sleeps.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Refresh interval", selection: Binding(get: { stats.refresh }, set: stats.setRefresh)) {
                    ForEach(Refresh.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 132)
            }.padding(.horizontal, 4)
            HStack(spacing: 10) {
                Toggle("Group stats", isOn: Binding(get: { stats.grouped }, set: stats.setGrouped))
                    .toggleStyle(.checkbox)
                Text(stats.grouped ? "Drag here or in the menu bar. ⌘-drag moves the group."
                     : "⌘-drag each stat anywhere in the menu bar.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
            }.padding(.leading, 4)
        }
    }
}

struct StatsPopup: View {
    let metric: Metric
    @ObservedObject var details: Details
    let configure: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: metric.symbol).foregroundStyle(.secondary).frame(width: 22)
                Spacer()
                Text(metric.name).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(action: configure) { Image(systemName: "gearshape").frame(width: 22, height: 22) }
                    .buttonStyle(.borderless).accessibilityLabel("Configure stats").help("Configure stats")
            }
            if let reading = details.reading {
                summary(reading).frame(height: 82)
                section(metric == .power ? "System draw" : (metric == .disk || metric == .network ? "Transfer history" : "Usage history"))
                if metric == .disk && reading.incoming == nil {
                    Text("Measuring disk activity…").font(.caption).foregroundStyle(.secondary).frame(height: 65)
                } else {
                    HistoryChart(metric: metric, points: details.history).frame(height: 65)
                }
                if !reading.cores.isEmpty {
                    HStack(alignment: .bottom, spacing: 2) {
                        ForEach(reading.cores.indices, id: \.self) { i in
                            let usage = reading.cores[i]
                            RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                                .overlay(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 2).fill(.blue.gradient).frame(height: max(1, 23 * usage / 100))
                                }
                                .help("Core \(i + 1) · \(Reading.percent(usage))")
                        }
                    }.frame(height: 23).accessibilityLabel("Usage by CPU core")
                }
                section("Details")
                fields(reading.details)
                if [.cpu, .memory, .disk].contains(metric) {
                    section(metric == .cpu ? "Top processes · 100% per core" : "Top processes")
                    if reading.processes.isEmpty {
                        Text(metric == .disk ? "No per-process transfers yet" : "Measuring activity…")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { fields(reading.processes, processes: true) }
                }
            } else {
                Spacer()
                if details.unavailable {
                    Image(systemName: "chart.bar.xaxis").font(.title).foregroundStyle(.secondary)
                    Text("No \(metric.name.lowercased()) reading available").foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 296, height: metric.popupHeight)
        .monospacedDigit()
    }

    private func section(_ title: String) -> some View {
        HStack(spacing: 7) {
            Rectangle().fill(.quaternary).frame(height: 1)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).fixedSize()
            Rectangle().fill(.quaternary).frame(height: 1)
        }
    }

    @ViewBuilder private func summary(_ reading: Reading) -> some View {
        if metric == .network {
            HStack {
                ForEach([false, true], id: \.self) { download in
                    let bytes = (download ? reading.incoming : reading.outgoing) ?? 0
                    let color: Color = download ? .blue : .red
                    VStack(spacing: 5) {
                        Label(download ? "Download" : "Upload", systemImage: download ? "arrow.down" : "arrow.up")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(Reading.rate(bytes)).font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(color).minimumScaleFactor(0.7).lineLimit(1)
                    }.frame(maxWidth: .infinity)
                }
            }
        } else {
            HStack(spacing: 24) {
                if metric == .power || metric == .battery {
                    VStack(spacing: 3) {
                        Image(systemName: metric == .power ? metric.symbol : (reading.charging ? "battery.100percent.bolt" : batterySymbol(reading.value)))
                            .font(.system(size: 29, weight: .medium)).foregroundStyle(metric.tint)
                        Text(reading.display(metric)).font(.system(size: 19, weight: .bold, design: .rounded))
                    }.frame(width: 90)
                } else {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 7)
                        let parts = reading.portions.isEmpty ? [reading.value] : reading.portions
                        ForEach(parts.indices, id: \.self) { i in
                            let angle = parts.prefix(i).reduce(0, +) / 100
                            Circle().trim(from: angle, to: min(1, angle + parts[i] / 100))
                                .stroke(segmentColor(i), lineWidth: 7)
                                .rotationEffect(.degrees(-90))
                        }
                        Text(reading.display(metric)).font(.system(size: 17, weight: .bold, design: .rounded))
                    }.frame(width: 70, height: 70).frame(width: 90)
                }
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(reading.summary, id: \.name) { field in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(field.text).font(.system(size: 13, weight: .semibold))
                            Text(field.name).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }.frame(width: 118, alignment: .leading)
            }
        }
    }

    private func batterySymbol(_ value: Double) -> String {
        let amount = Int((min(100, max(0, value)) / 25).rounded()) * 25
        return "battery.\(amount)percent"
    }

    private func segmentColor(_ index: Int) -> Color {
        switch (metric, index) {
        case (.cpu, 0), (.memory, 1): return .red
        case (.cpu, 2): return .gray
        case (.memory, 2): return .orange
        default: return metric.tint
        }
    }

    private func fields(_ list: [Reading.Field], processes: Bool = false) -> some View {
        VStack(spacing: 4) {
            ForEach(list.indices, id: \.self) { i in
                let field = list[i]
                HStack(spacing: 6) {
                    if !processes {
                        let color: Color = ["Write · all disks", "Total upload"].contains(field.name) ? .red : segmentColor(i)
                        RoundedRectangle(cornerRadius: 2).fill(color.opacity(i < 3 ? 0.9 : 0.35)).frame(width: 7, height: 7)
                    }
                    Text(field.name).lineLimit(1).layoutPriority(processes ? 0 : 2)
                    Spacer(minLength: 4)
                    Text(field.text).fontWeight(.medium).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                }
            }
        }.font(.system(size: 12))
    }
}

private struct HistoryChart: View {
    let metric: Metric
    let points: [HistoryPoint]

    var body: some View {
        Canvas { context, size in
            guard let last = points.last else { return }
            let transfer = metric == .network || metric == .disk
            let recent = points.filter { $0.time >= last.time - 90 && (!transfer || $0.incoming != nil) }
            let span = max(1, last.time - (recent.first?.time ?? last.time))
            let height = transfer ? size.height / 2 : size.height
            let limit = transfer ? max(1, recent.map { max($0.incoming ?? 0, $0.outgoing ?? 0) }.max() ?? 1)
                : (metric == .power ? max(1, recent.map(\.value).max() ?? 1) : 100)
            for i in 1...3 {
                context.fill(Path(CGRect(x: 0, y: size.height * CGFloat(i) / 4, width: size.width, height: 0.5)),
                             with: .color(.secondary.opacity(0.2)))
            }
            func plot(_ color: Color, flipped: Bool, value: (HistoryPoint) -> Double?) {
                var path = Path()
                var start: CGFloat?
                for point in recent {
                    guard let v = value(point) else { continue }
                    let x = size.width * (1 - (last.time - point.time) / span)
                    let y = height + (flipped ? 1 : -1) * height * min(1, max(0, v / limit))
                    if start == nil {
                        start = max(0, x - 1.5)
                        path.move(to: CGPoint(x: start!, y: y))
                    }
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                guard let start else { return }
                context.stroke(path, with: .color(color), lineWidth: 1.4)
                path.addLine(to: CGPoint(x: size.width, y: height))
                path.addLine(to: CGPoint(x: start, y: height))
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.85), color.opacity(0.16)]),
                    startPoint: CGPoint(x: 0, y: flipped ? size.height : 0), endPoint: CGPoint(x: 0, y: height)))
            }
            if transfer {
                plot(.red, flipped: false) { $0.outgoing }
                plot(.blue, flipped: true) { $0.incoming }
            } else { plot(metric.tint, flipped: false) { $0.value } }
        }
        .clipped().accessibilityLabel("Last 90 seconds")
    }
}

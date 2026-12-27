import SwiftUI

enum SetupStep: Int, CaseIterable {
    case welcome, access, stats, layout

    var title: String {
        switch self {
        case .welcome: "Welcome to Sauce"
        case .access: "Connect your menu bar"
        case .stats: "Pick your stats"
        case .layout: "Arrange your menu bar"
        }
    }
}

struct SetupView: View {
    @ObservedObject var model: Organizer
    @ObservedObject var stats: Stats
    let step: SetupStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var last: Bool { step == .layout || (step == .stats && !model.connected) }

    private func advance(by delta: Int) {
        model.notice = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            if delta > 0 && last { model.finishSetup() }
            else { model.setup = SetupStep(rawValue: step.rawValue + delta) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: Mark.image(32))
                Text(step == .welcome ? "Sauce" : step.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                if !last {
                    Button("Skip setup") { model.finishSetup() }.buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 24).frame(height: 52)
            Group {
                switch step {
                case .welcome:
                    VStack(spacing: 16) {
                        MenuDemo()
                        Text(step.title).font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("Keep your favorites in sight. Drag the rest into a second bar that appears when you hover, or hide them altogether.")
                            .foregroundStyle(.secondary).font(.system(size: 15))
                            .multilineTextAlignment(.center).lineSpacing(3).frame(width: 435)
                    }
                case .access:
                    AccessView(model: model)
                case .stats:
                    StatChoices(stats: stats).padding(.horizontal, 24)
                case .layout:
                    VStack(spacing: 10) {
                        Text("Drag icons between rows or along a row. Changes are saved as you go.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Arrangement(model: model)
                    }.padding(.horizontal, 24)
                }
            }
            .id(step)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = model.notice {
                Text(message).font(.caption).foregroundStyle(model.waitingForIcon ? Color.secondary : .orange).lineLimit(2)
                    .padding(.horizontal, 24).padding(.bottom, 6)
            }
            Divider()
            HStack {
                if step != .welcome {
                    Button("Back") { advance(by: -1) }.buttonStyle(.borderless)
                }
                Spacer()
                Button(last ? "Finish" : step == .welcome ? "Get started" :
                       step == .access && !model.connected ? "Continue with stats only" : "Continue") {
                    advance(by: 1)
                }
                .buttonStyle(SetupButton()).keyboardShortcut(.defaultAction)
            }
            .overlay {
                HStack(spacing: 6) {
                    ForEach(SetupStep.allCases, id: \.self) { page in
                        Capsule().fill(page == step ? sauceColor : Color.secondary.opacity(0.28))
                            .frame(width: page == step ? 21 : 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(step.rawValue + 1) of 4")
            }
            .padding(.horizontal, 24).frame(height: 64)
        }
        .frame(width: 596, height: 514)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct SetupButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fontWeight(.semibold).foregroundStyle(.white)
            .padding(.horizontal, 17).frame(height: 32)
            .background(sauceColor.gradient, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct StatChoices: View {
    @ObservedObject var stats: Stats

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose the readings you want at a glance. You can change these anytime in Stats.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 9) {
                ForEach(Metric.allCases) { metric in
                    let selected = stats.widgets[metric] != .off
                    Button {
                        stats.setWidget(selected ? .off : .value, for: metric)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: metric.symbol).font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white).frame(width: 33, height: 33)
                                .background(metric.tint.gradient, in: RoundedRectangle(cornerRadius: 9))
                            Text(metric.name).font(.system(size: 14, weight: .medium))
                            Spacer()
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17)).foregroundStyle(selected ? sauceColor : .secondary.opacity(0.5))
                        }
                        .padding(.horizontal, 14).frame(height: 56)
                        .background(selected ? sauceColor.opacity(0.08) : Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(selected ? sauceColor.opacity(0.65) : .primary.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(metric.name).accessibilityValue(selected ? "On" : "Off")
                }
            }
            Toggle("Group stats into one menu bar item", isOn: Binding(get: { stats.grouped }, set: stats.setGrouped))
                .toggleStyle(.checkbox)
            Text("Turn grouping off to place individual stats between apps.")
                .font(.caption).foregroundStyle(.secondary).padding(.top, -10)
        }
    }
}

// One short demonstration per visit. There is no animation clock at rest.
private struct MenuDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowered = false
    @State private var released = false
    @State private var replay = 0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 30)
                .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.47, blue: 0.22), sauceColor,
                                               Color(red: 0.68, green: 0.07, blue: 0.15)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(.white.opacity(0.09)).frame(width: 310).offset(x: -160, y: 58)
            Circle().fill(.white.opacity(0.08)).frame(width: 400).offset(x: 195, y: -146)
            VStack(spacing: 12) {
                HStack(spacing: 19) {
                    Image(nsImage: Mark.image(27))
                    Text("Sauce").fontWeight(.bold)
                    Spacer()
                    Image(systemName: "headphones")
                    Color.clear.frame(width: 26, height: 26)
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                    Text("9:41").fontWeight(.medium)
                }
                .padding(.horizontal, 20).frame(width: 412, height: 52)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
                HStack(spacing: 22) {
                    Image(systemName: "moon.fill")
                    Image(systemName: "music.note")
                    Color.clear.frame(width: 26, height: 26)
                    Image(systemName: "calendar")
                }
                .frame(width: 196, height: 52).background(.regularMaterial, in: Capsule())
                .offset(x: 61).opacity(lowered ? 1 : 0.72)
            }
            .font(.system(size: 16, weight: .medium))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 5)
            Image(systemName: "bolt.fill").font(.system(size: 17, weight: .bold))
                .frame(width: 32, height: 32).foregroundStyle(.white)
                .background(.orange.gradient, in: RoundedRectangle(cornerRadius: 9))
                .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                .scaleEffect(released ? 1 : 1.12)
                .overlay {
                    Image(systemName: "cursorarrow").font(.system(size: 23, weight: .bold))
                        .foregroundStyle(.black).shadow(color: .white, radius: 1.5)
                        .offset(x: 14, y: 18).opacity(released ? 0 : 1)
                }
                .offset(x: lowered ? 82 : 35, y: lowered ? 32 : -32)
        }
        .frame(width: 526, height: 192).clipShape(RoundedRectangle(cornerRadius: 30))
        // The clipped circles extend under Skip setup. Only the replay
        // button above the illustration should receive clicks.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay(alignment: .bottomTrailing) {
            Button { replay += 1 } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 29, height: 29)
                    .background(.black.opacity(0.2), in: Circle())
            }
            .buttonStyle(.plain).padding(14).help("Replay animation").accessibilityLabel("Replay animation")
        }
        .task(id: replay) {
            if reduceMotion && replay == 0 { lowered = true; released = true; return }
            lowered = false
            released = false
            do {
                try await Task.sleep(for: .milliseconds(500))
                withAnimation(.spring(duration: 0.85, bounce: 0.18)) { lowered = true }
                try await Task.sleep(for: .milliseconds(800))
                withAnimation(.easeOut(duration: 0.28)) { released = true }
            } catch { return }
        }
    }
}

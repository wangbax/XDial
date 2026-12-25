import SwiftUI

// Reuse the Mac map and pulse sampler. Only the platform palette and the
// extension's snapshot type differ. Missing direct counters never emit pulses.
typealias XDialPalette = XDialTheme
extension XDialTheme {
    static var textSecondary: Color { inkSecondary }
    static var elevated: Color { surface }
}

typealias ProviderTrafficSnapshot = TrafficTotals
extension TrafficTotals {
    init(downloadBytes: Int64, uploadBytes: Int64) {
        self.init(uploadBytes: uploadBytes, downloadBytes: downloadBytes)
    }
}

enum DashboardTool: String, Identifiable {
    case ai, history, lines
    var id: String { rawValue }
}

struct MobileDashboard: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let traffic: LocalTraffic
    let rate: TrafficRate
    let scene: Scenario?
    @Binding var tool: DashboardTool?

    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 18) {
                metric(app.tr("下载", "Down"), "arrow.down", rate.downloadBytesPerSecond,
                       XDialTheme.accent)
                metric(app.tr("上传", "Up"), "arrow.up", rate.uploadBytesPerSecond,
                       XDialTheme.warning)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("traffic-rate")
            HStack {
                Label(app.tr("本次流量", "Session"), systemImage: "chart.bar.fill")
                Spacer()
                if app.isConnected, rate != .unavailable {
                    let quantity = LocalTraffic.quantity(traffic.totalBytes)
                    Text(quantity.value + " " + quantity.unit).monospacedDigit()
                } else {
                    Text("—")
                }
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(XDialTheme.inkSecondary)
            .contentShape(Rectangle())
            .onTapGesture { tool = .history }
            .accessibilityAddTraits(.isButton)
            Divider()
            HStack(spacing: 8) {
                Label(app.tr("默认出口", "Default route"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(XDialTheme.inkSecondary)
                Spacer(minLength: 0)
                Text(scene.map { app.profile.mobileTargetName($0.defaultTargetID, chinese: app.language == .zh) } ?? "—")
                    .fontWeight(.semibold).lineLimit(1)
                    .foregroundStyle(XDialTheme.ink)
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                shortcut(.ai, "arrow.triangle.branch", app.tr("AI 分流", "AI routes"))
                shortcut(.lines, "network", app.tr("线路", "Lines"))
                shortcut(.history, "chart.xyaxis.line", app.tr("统计", "Usage"))
            }
        }
        .xdialCard(padding: 16)
    }

    private func shortcut(_ destination: DashboardTool, _ icon: String, _ label: String) -> some View {
        Button { tool = destination } label: {
            Label(label, systemImage: icon)
                .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(XDialTheme.accent.opacity(0.085), in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("dashboard-" + destination.rawValue)
    }

    private func metric(_ title: String, _ symbol: String, _ speed: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(TrafficRate.format(speed)).font(.system(.title3, design: .rounded, weight: .bold))
                .monospacedDigit().foregroundStyle(XDialTheme.ink)
                .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.65)
            ProgressView(value: min(1, (speed ?? 0) / traffic.peak))
                .tint(tint).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: speed)
    }
}

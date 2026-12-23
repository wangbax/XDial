import SwiftUI

extension LocalProxyModel {
    var takeoverTitle: String {
        if useTUN { return "TUN 模式" }
        return systemProxyActive || (!running && linked) ? "系统代理" : "本机代理"
    }

    var connectionTitle: String {
        if applyingProxy { return "更新中" }
        guard running, !requiresVPN else { return statusTitle }
        if useTUN { return "TUN 运行中" }
        return systemProxyActive ? "系统代理已接入" : "仅本机代理"
    }

    var statusColor: Color {
        if connecting || applyingProxy { return XDialPalette.progress }
        if !running { return XDialPalette.textSecondary }
        if requiresVPN && !vpnReady { return XDialPalette.warning }
        return systemProxyActive || useTUN ? XDialPalette.success : XDialPalette.proxyOnly
    }
}

private extension View {
    func dashboardCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return background(XDialPalette.surface, in: shape)
            .overlay { shape.strokeBorder(XDialPalette.divider.opacity(0.65)) }
            .shadow(color: XDialPalette.textPrimary.opacity(0.045), radius: 8, y: 3)
    }
}

struct DaylightOverview: View {
    @ObservedObject var model: LocalProxyModel
    let traffic: LocalTraffic
    let now: Date
    let showRules: () -> Void
    let showControls: () -> Void

    private var region: String { model.selection?.region ?? "" }
    private var scenario: String {
        if model.mode == .automatic && model.selection == nil { return "等待识别" }
        if model.mode == .company || model.mode == .automatic { return model.currentScenario?.name ?? "未选择" }
        return model.mode.rawValue
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 560
            VStack(spacing: compact ? 10 : 14) {
                ZStack(alignment: .bottom) {
                    LocalRegionMap(region: region).equatable()
                    metrics.padding(.bottom, compact ? 12 : 24)
                    power.padding(.bottom, compact ? 6 : 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                TrafficStrip(traffic: traffic).frame(height: compact ? 66 : 78).dashboardCard()
                HStack(spacing: 14) {
                    rules
                    VStack(spacing: 12) {
                        control(symbol: "arrow.triangle.branch", title: model.mode.rawValue, detail: accessDetail,
                                color: XDialPalette.accent)
                        control(symbol: "desktopcomputer", title: "本机地址", detail: model.address,
                                color: XDialPalette.download)
                    }
                }.frame(height: compact ? 152 : 174)
            }
            .padding(.bottom, compact ? 14 : 24)
            .frame(maxWidth: 1110).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var metrics: some View {
        GeometryReader { geometry in
            let total = LocalTraffic.quantity(Double(traffic.totals.downloadBytes) + Double(traffic.totals.uploadBytes))
            let clock = LocalTraffic.clock(model.startedAt.map { now.timeIntervalSince($0) } ?? 0)
            HStack {
                VStack(alignment: .trailing, spacing: 26) {
                    metric("SESSION", "运行时长", clock, left: true)
                    metric("TRAFFIC", "本次流量", total.value, unit: total.unit, left: true)
                }
                Spacer(minLength: 160)
                VStack(alignment: .leading, spacing: 26) {
                    if model.mode == .automatic {
                        let name = Locale(identifier: "zh-Hans").localizedString(forRegionCode: region)
                        metric("REGION", "直连出口", region.isEmpty ? "未知" : name ?? region, unit: region)
                            .help("直连网络的出口地区，标记仅代表地区")
                    } else {
                        metric("MODE", "接管方式", model.takeoverTitle)
                    }
                    metric("SCENE", "当前场景", scenario).help(model.selection?.reason ?? scenario)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, max(18, geometry.size.width * 0.25 - 158))
        }
    }

    private func metric(_ code: String, _ title: String, _ value: String, unit: String = "", left: Bool = false) -> some View {
        VStack(alignment: left ? .trailing : .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(code).tracking(1.2).font(.system(size: 10, weight: .semibold))
                Text("· " + title).font(.system(size: 11, weight: .medium))
            }.foregroundStyle(XDialPalette.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: left ? 23 : 19, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.72)
                if !unit.isEmpty {
                    Text(unit).font(.system(size: 12, weight: .semibold)).foregroundStyle(XDialPalette.textSecondary)
                }
            }.frame(height: 28)
        }
        .frame(width: 158, alignment: left ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    private var power: some View {
        HStack(spacing: 13) {
            HStack(spacing: 8) {
                if model.connecting || model.applyingProxy {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(model.statusColor).frame(width: 8, height: 8)
                        .background { Circle().fill(model.statusColor.opacity(0.12)).padding(-4) }
                }
                Text(model.connectionTitle).font(.system(size: 13, weight: .semibold))
            }
            Button {
                if model.running { model.stop() } else { model.start() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "power")
                    Text(model.running ? "断开" : model.actionTitle)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.running ? XDialPalette.danger : XDialPalette.surface)
                .padding(.horizontal, 14).frame(height: 31)
                .background(model.running ? XDialPalette.danger.opacity(0.09) : XDialPalette.primaryAction, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(model.applyingProxy || (!model.running && !model.canStart))
            .accessibilityLabel(model.actionTitle).help(model.actionTitle)
        }
        .padding(.leading, 20).padding(.trailing, 6).frame(height: 43)
        .background(XDialPalette.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(XDialPalette.divider.opacity(0.8)) }
        .shadow(color: XDialPalette.textPrimary.opacity(0.07), radius: 10, y: 4)
        .help(model.proxySummary)
    }

    private var accessDetail: String {
        if model.mode == .automatic && !model.surveyStatus.isEmpty { return model.surveyStatus }
        if model.needsUpstream && model.upstream == nil { return "请选择 MyIP 线路" }
        if model.mode == .automatic { return model.selection?.reason ?? "等待场景识别" }
        if model.mode == .company { return model.requiresVPN ? "需要公司 VPN" : "无需 VPN" }
        return model.mode == .myIP ? "所有请求使用 MyIP" : "按服务选择出口"
    }

    private func control(symbol: String, title: String, detail: String, color: Color) -> some View {
        Button(action: showControls) {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(color).frame(width: 38, height: 38)
                    .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary).lineLimit(1)
                        .monospacedDigit().help(detail)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(XDialPalette.textSecondary)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).dashboardCard().help("显示网络控制")
    }

    private var rules: some View {
        let groups = LocalRoutes.groups(for: model).filter { $0.index != nil }
        return Button(action: showRules) {
            VStack(spacing: 0) {
                HStack {
                    Text("分流规则").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    HStack(spacing: 4) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.accent)
                }.padding(.bottom, 8)
                if !groups.isEmpty && (model.mode != .automatic || model.selection != nil) {
                    ForEach(groups.prefix(3)) { group in
                        HStack(spacing: 9) {
                            Image(systemName: group.icon.0).foregroundStyle(group.icon.1).frame(width: 19)
                            Text(group.name).font(.system(size: 13, weight: .medium))
                            Spacer()
                            let color = group.badgeColor
                            Text(group.label).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(color).frame(width: 56, height: 22)
                                .background(color.opacity(0.08), in: Capsule())
                        }.frame(maxHeight: .infinity)
                    }
                } else {
                    Text(rulesDescription).font(.system(size: 13)).foregroundStyle(XDialPalette.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }.padding(.vertical, 15).padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).dashboardCard().help("查看分流规则")
    }

    private var rulesDescription: String {
        if model.mode == .automatic && model.selection == nil { return model.surveyStatus }
        if model.needsUpstream && model.upstream == nil { return "在网络控制中添加 MyIP 线路后即可启动。" }
        if model.mode == .myIP { return "所有请求都经所选的 MyIP 线路转发。" }
        return "\(scenario) · 按场景分流"
    }
}

private struct TrafficStrip: View {
    let traffic: LocalTraffic

    var body: some View {
        HStack(spacing: 20) {
            rate("下载", "arrow.down", traffic.downloads.last, XDialPalette.download)
            Rectangle().fill(XDialPalette.divider).frame(width: 1, height: 32)
            rate("上传", "arrow.up", traffic.uploads.last, XDialPalette.upload)
            Canvas { context, size in
                let pitch = size.width / CGFloat(LocalTraffic.capacity)
                let width = min(pitch * 0.57, 5)
                let mid = size.height / 2
                let peak = max(1, traffic.downloads.max() ?? 0, traffic.uploads.max() ?? 0)
                let gap = LocalTraffic.capacity - traffic.downloads.count
                for i in 0..<LocalTraffic.capacity {
                    let x = pitch * (CGFloat(i) + 0.5) - width / 2
                    let down = i < gap ? 0 : traffic.downloads[i - gap]
                    let up = i < gap ? 0 : traffic.uploads[i - gap]
                    let height = (mid - 2) * down / peak
                    let depth = (mid - 2) * up / peak
                    let base = CGRect(x: x, y: mid - 1, width: width, height: 2)
                    context.fill(Path(roundedRect: base, cornerRadius: 1), with: .color(XDialPalette.divider))
                    if down > 0 {
                        let bar = CGRect(x: x, y: mid - 2 - height, width: width, height: max(1, height))
                        context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(XDialPalette.download))
                    }
                    if up > 0 {
                        let bar = CGRect(x: x, y: mid + 2, width: width, height: max(1, depth))
                        context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(XDialPalette.upload))
                    }
                }
            }.frame(height: 47).help("最近 60 次采样 · 上方为下载，下方为上传").accessibilityHidden(true)
        }.padding(.horizontal, 24)
    }

    private func rate(_ name: String, _ symbol: String, _ value: Double?, _ color: Color) -> some View {
        let current = LocalTraffic.quantity(value ?? 0)
        return VStack(alignment: .leading, spacing: 3) {
            Label(name, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(current.value).font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit()
                Text(current.unit + "/s").font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            }
        }.frame(width: 105, alignment: .leading).accessibilityElement(children: .combine)
    }
}

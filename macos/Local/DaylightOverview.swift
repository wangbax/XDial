import SwiftUI

extension LocalProxyModel {
    var takeoverTitle: String {
        if useTUN { return "TUN 模式" }
        return systemProxyActive || (!running && linked) ? "系统代理" : "本机代理"
    }

    var connectionTitle: String {
        if stopping { return statusTitle }
        if applyingProxy { return "更新中" }
        guard running, !requiresVPN else { return statusTitle }
        if useTUN { return "TUN 运行中" }
        return systemProxyActive ? "系统代理已接入" : "仅本机代理"
    }

    var statusColor: Color {
        if busy { return XDialPalette.progress }
        if !running { return XDialPalette.textSecondary }
        if requiresVPN && !vpnReady { return XDialPalette.warning }
        return systemProxyActive || useTUN ? XDialPalette.success : XDialPalette.proxyOnly
    }
}

struct DaylightOverview: View {
    @ObservedObject var model: LocalProxyModel
    let traffic: LocalTraffic
    let now: Date
    let showRules: () -> Void
    let showUsage: () -> Void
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
                    LocalRegionMap(region: region, pulses: model.running && !model.stopping && traffic.region == region
                                   ? traffic.pulses : []).equatable()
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
                    Button(action: showUsage) {
                        metric("TRAFFIC", "本次流量", total.value, unit: total.unit, left: true)
                            .contentShape(Rectangle())
                    }.buttonStyle(LocalPressStyle()).help("查看流量统计")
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
                if model.busy {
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
                    Text(model.running && !model.busy ? "断开" : model.actionTitle)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.running ? XDialPalette.danger : XDialPalette.surface)
                .padding(.horizontal, 14).frame(height: 31)
                .background(model.running ? XDialPalette.danger.opacity(0.09) : XDialPalette.primaryAction, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(LocalPressStyle()).disabled(!model.canToggle)
            .accessibilityLabel(model.actionTitle).help(model.actionTitle)
        }
        .padding(.leading, 20).padding(.trailing, 6).frame(height: 43)
        .background(XDialPalette.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(XDialPalette.divider.opacity(0.8)) }
        .shadow(color: XDialPalette.textPrimary.opacity(0.07), radius: 10, y: 4)
        .interactionMotion(LocalMotion.release, value: model.connectionTitle)
        .help(model.proxySummary)
    }

    private var accessDetail: String {
        if model.mode == .automatic && !model.surveyStatus.isEmpty { return model.surveyStatus }
        if model.needsUpstream && model.upstream == nil { return "请选择代理线路" }
        if model.mode == .automatic { return model.selection?.reason ?? "等待场景识别" }
        if model.mode == .company { return model.requiresVPN ? "需要公司 VPN" : "无需 VPN" }
        return model.mode == .globalProxy ? "使用「\(model.upstream?.name ?? "未选择")」" : "按服务选择出口"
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
        }.buttonStyle(LocalPressStyle(scale: 0.987)).dashboardCard().help("显示网络控制")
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
                            Text(group.name).font(.system(size: 13, weight: .medium)).fixedSize()
                            Spacer()
                            let color = group.badgeColor
                            Text(group.label).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(color).lineLimit(1).truncationMode(.middle).help(group.label).padding(.horizontal, 10)
                                .frame(minWidth: 56).frame(height: 22)
                                .background(color.opacity(0.08), in: Capsule())
                        }.frame(maxHeight: .infinity)
                    }
                } else {
                    Text(rulesDescription).font(.system(size: 13)).foregroundStyle(XDialPalette.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }.padding(.vertical, 15).padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle(scale: 0.987)).dashboardCard().help("查看分流规则")
    }

    private var rulesDescription: String {
        if model.mode == .automatic && model.selection == nil { return model.surveyStatus }
        if model.needsUpstream && model.upstream == nil { return "请先在「配置 → 代理线路」中添加 SOCKS5 线路。" }
        if model.mode == .globalProxy { return "进入 XDial 的请求都经「\(model.upstream?.name ?? "未选择")」转发。" }
        guard let exit = model.currentScenario?.defaultOutbound else { return "等待识别网络" }
        return "\(scenario) · 未命中规则时走\(DomainRoute.label(exit))"
    }
}

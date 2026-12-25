import SwiftUI

enum LocalDestination { case home, controls, usage, routes, lines }

struct LocalMenuPanel: View {
    @ObservedObject var model: LocalProxyModel
    let open: (LocalDestination) -> Void
    let toggle: () -> Void
    let quit: () -> Void

    @AppStorage("dashboardAppearance") private var appearance = "light"
    @Environment(\.colorScheme) private var systemScheme
    @State private var traffic = LocalTraffic()
    @State private var now = Date()
    @State private var copied: String?

    private var scheme: ColorScheme {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: systemScheme
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            summary.padding(.top, 12)
            progressRows.padding(.top, 12).padding(.bottom, 18)
            LocalDivider()
            details
            LocalDivider()
            actions.padding(.top, 14)
        }
        .padding(.horizontal, 18).padding(.vertical, 16).frame(width: 358)
        .background {
            ZStack {
                LinearGradient(colors: [XDialPalette.elevated, XDialPalette.surface, XDialPalette.canvas],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [XDialPalette.accent.opacity(0.09), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 230)
                RadialGradient(colors: [XDialPalette.download.opacity(0.065), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 200)
            }
        }
        .foregroundStyle(XDialPalette.textPrimary).tint(XDialPalette.accent)
        .environment(\.colorScheme, scheme)
        .onReceive(model.liveTraffic) { sample in
            traffic = sample
            now = Date()
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            copied = nil
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(nsImage: LocalProxyView.dial).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
            Text("XDial").font(.system(size: 18, weight: .bold, design: .rounded))
            HStack(spacing: 6) {
                Circle().fill(model.statusColor).frame(width: 6, height: 6)
                Text(model.busy || !model.running || (model.requiresVPN && !model.vpnReady)
                     ? model.connectionTitle : model.takeoverTitle)
                if let start = model.startedAt, !model.busy {
                    Text(LocalTraffic.clock(now.timeIntervalSince(start))).monospacedDigit()
                }
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            .lineLimit(1).minimumScaleFactor(0.85).help(model.proxySummary)
            Spacer(minLength: 0)
            LocalIconButton(symbol: "gearshape", label: "网络控制") { open(.controls) }
            Menu {
                Button("代理线路…") { open(.lines) }
                Button("分流规则…") { open(.routes) }
                Button("流量统计…") { open(.usage) }
                Divider()
                Button("退出 XDial", action: quit).keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(XDialPalette.textSecondary).frame(width: 24, height: 26)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("更多操作").help("更多操作")
        }.frame(height: 32)
    }

    private func quantity(_ bytes: Double) -> String {
        let value = LocalTraffic.quantity(bytes)
        return value.value + " " + value.unit
    }

    private var progressRows: some View {
        VStack(spacing: 15) {
            speed("下载", "arrow.down", traffic.downloads.last, traffic.totals.downloadBytes, XDialPalette.download)
            speed("上传", "arrow.up", traffic.uploads.last, traffic.totals.uploadBytes, XDialPalette.upload)
            MenuProgressRow(title: "直连占比", icon: "arrow.up.right", color: XDialPalette.accent,
                            number: traffic.directShare.map { String(format: "%.0f", $0 * 100) } ?? "—",
                            unit: traffic.directShare == nil ? "" : "%", total: quantity(Double(traffic.directBytes)),
                            fraction: traffic.directShare ?? 0)
                .help("直连上传和下载占本次总流量的比例")
        }
    }

    private func speed(_ title: String, _ icon: String, _ rate: Double?, _ bytes: UInt64, _ color: Color) -> some View {
        let value = LocalTraffic.quantity(rate ?? 0)
        return MenuProgressRow(title: title, icon: icon, color: color, number: rate == nil ? "—" : value.value,
                               unit: rate == nil ? "" : value.unit + "/s", total: quantity(Double(bytes)),
                               fraction: (rate ?? 0) / traffic.peak)
            .help("下载和上传共用最近 60 次采样的最高速度作为满格刻度。左侧是本次累计" + title + "量。")
    }

    private var summary: some View {
        Button { open(.usage) } label: {
            HStack(spacing: 6) {
                Text("本次流量").font(.system(size: 12, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
                Text(quantity(traffic.totalBytes))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text("流量统计").font(.system(size: 12, weight: .medium)).foregroundStyle(XDialPalette.accent)
                chevron
            }.frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle()).help("查看流量统计")
    }

    private var region: String {
        guard model.mode == .automatic else { return "手动模式 · 未检测" }
        guard let code = model.selection?.region, !code.isEmpty else { return "暂未识别" }
        let name = Locale(identifier: "zh-Hans").localizedString(forRegionCode: code)
        return name.map { $0 + "  " + code } ?? code
    }

    private var scene: String {
        switch model.mode {
        case .automatic: model.selection == nil ? "等待识别" : model.currentScenario?.name ?? "未选择"
        case .company: model.currentScenario?.name ?? "未选择"
        case .ai, .globalProxy: model.mode.rawValue
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            row("globe.asia.australia", "直连出口", region, .controls)
            row("square.stack.3d.up", model.mode == .automatic ? "自动场景" : "接入方式", scene, .routes)
            if model.pendingLogin != nil {
                row("lock.shield", "公司 VPN", "等待登录", .controls)
            } else if model.needsUpstream {
                row("network", "代理线路", model.upstream?.name ?? "未选择", .lines)
            } else {
                let fallback = model.currentScenario?.defaultOutbound.map(DomainRoute.label) ?? "未选择"
                row("arrow.triangle.branch", "默认出口", fallback, .routes)
            }
            HStack(spacing: 7) {
                Image(systemName: "desktopcomputer").frame(width: 18)
                Text(model.address).font(.system(size: 12, design: .rounded)).monospacedDigit()
                Spacer(minLength: 2)
                copy("SOCKS5h", "socks5h")
                copy("HTTP", "http")
            }
            .foregroundStyle(XDialPalette.textSecondary).frame(height: 38)
        }.padding(.vertical, 5)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(XDialPalette.textSecondary.opacity(0.6))
    }

    private func row(_ symbol: String, _ title: String, _ value: String, _ destination: LocalDestination) -> some View {
        Button { open(destination) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(XDialPalette.accent)
                Text(title).fontWeight(.medium).fixedSize()
                Spacer(minLength: 8)
                Text(value).foregroundStyle(XDialPalette.textSecondary).lineLimit(1).truncationMode(.middle)
                chevron
            }.font(.system(size: 13)).frame(height: 35).contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle()).help(title + " · " + value)
    }

    private func copy(_ title: String, _ scheme: String) -> some View {
        let done = copied == scheme
        return Button {
            model.copyAddress(scheme)
            copied = scheme
        } label: {
            HStack(spacing: 4) {
                Image(systemName: done ? "checkmark" : "doc.on.doc")
                Text(title)
            }.font(.system(size: 10, weight: .semibold))
                .foregroundStyle(done ? XDialPalette.success : XDialPalette.accent)
                .padding(.horizontal, 8).frame(height: 24)
                .background(XDialPalette.accent.opacity(0.08), in: Capsule())
        }.buttonStyle(LocalPressStyle()).disabled(!model.running || model.busy)
            .opacity(model.running ? 1 : 0.48)
            .accessibilityLabel(done ? "已复制" : "复制" + title + "地址").help("复制 " + title + " 地址")
    }

    private var actions: some View {
        HStack {
            Button { open(.home) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.up.right").fontWeight(.bold)
                    Text("打开 XDial").fontWeight(.semibold)
                }
                .foregroundStyle(XDialPalette.surface)
                .padding(.horizontal, 17).frame(height: 34)
                .background(XDialPalette.textPrimary, in: Capsule())
            }.buttonStyle(LocalPressStyle()).accessibilityLabel("打开 XDial 控制面板")
            Spacer(minLength: 5)
            let action = model.running ? XDialPalette.danger : XDialPalette.accent
            Button(action: toggle) {
                Label(model.actionTitle, systemImage: "power")
                    .lineLimit(1).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.canToggle ? action : XDialPalette.disabled)
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(action.opacity(0.09), in: Capsule())
            }.buttonStyle(LocalPressStyle()).disabled(!model.canToggle).help(model.proxySummary)
        }
    }
}

private struct MenuProgressRow: View {
    let title: String
    let icon: String
    let color: Color
    let number: String
    let unit: String
    let total: String
    let fraction: Double

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 18).accessibilityHidden(true)
                Text(title).fontWeight(.medium)
                Text(total).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(number).font(.system(size: 17, weight: .semibold, design: .rounded))
                    if !unit.isEmpty {
                        Text(unit).font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
                    }
                }
            }
            .font(.system(size: 13, weight: .regular)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            GeometryReader { proxy in
                Capsule().fill(color.opacity(0.12))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color.gradient)
                            .frame(width: proxy.size.width * min(1, max(0, fraction)))
                            .interactionMotion(LocalMotion.panel, value: fraction)
                    }
            }
            .frame(height: 6).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

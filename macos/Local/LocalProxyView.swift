import SwiftUI

private enum DashboardTab: String, CaseIterable {
    case home = "网络概览", routes = "分流规则", usage = "流量统计", latency = "AI 测速", log = "连接日志"

    var item: (symbol: String, title: String) {
        switch self {
        case .home: ("rectangle.grid.2x2.fill", "概览")
        case .routes: ("arrow.triangle.branch", "分流")
        case .usage: ("chart.bar.fill", "统计")
        case .latency: ("gauge.with.dots.needle.50percent", "测速")
        case .log: ("list.bullet.rectangle", "日志")
        }
    }

    func prompt(for model: AccessMode, includeAI: Bool) -> String {
        switch self {
        case .routes where model == .myIP: "搜索线路、服务器或端口"
        case .routes where model == .company && !includeAI: "搜索公司场景"
        case .home, .routes: "搜索服务、域名或出口"
        case .usage: "搜索统计中的域名"
        case .latency: "搜索服务或测速目标"
        case .log: "搜索连接域名或 IP"
        }
    }
}

struct LocalProxyView: View {
    private static let dial: NSImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    @ObservedObject var model: LocalProxyModel
    let setPinned: (Bool) -> Void
    @Namespace private var tabIndicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var section = DashboardTab.home
    @State private var adding = false
    @State private var pinned = false
    @State private var query = ""
    @State private var showingPanel = false
    @State private var traffic = LocalTraffic()
    @State private var now = Date()
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("dashboardShowStats") private var stats = true
    @AppStorage("dashboardAppearance") private var appearance = "light"

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private var sampling: Bool { section == .home || stats }

    private func toggleInspector() {
        showingPanel.toggle()
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation
            VStack(spacing: 0) {
                titleBar
                if !showingPanel, let message = model.message {
                    HStack {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(XDialPalette.warning)
                            .textSelection(.enabled).lineLimit(3).help(message)
                        Spacer()
                        LocalIconButton(symbol: "xmark", label: "关闭提示") { model.message = nil }
                    }.padding(.horizontal, 12).padding(.vertical, 4).dashboardCard().padding(.bottom, 8)
                }
                if section == .home {
                    DaylightOverview(model: model, traffic: traffic, now: now,
                                     showRules: { section = .routes }, showUsage: { section = .usage },
                                     showControls: { showingPanel = true })
                        .dashboardEntrance()
                } else {
                    if stats {
                        TrafficStrip(traffic: traffic).frame(height: 66).dashboardCard().padding(.bottom, 14)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                    content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    footer
                }
            }
            .interactionMotion(LocalMotion.disclosure, value: stats)
            .interactionMotion(LocalMotion.release, value: model.message != nil)
            .frame(maxWidth: 1110).padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 860, minHeight: 566)
        .background(LinearGradient(colors: [XDialPalette.elevated, XDialPalette.canvas],
                                   startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(showingPanel)
        .allowsHitTesting(!showingPanel)
        .overlay(alignment: .trailing) {
            ZStack(alignment: .trailing) {
                // Keep the transition anchored to the window while the drawer leaves.
                Color.clear.allowsHitTesting(false)
                if showingPanel {
                    XDialPalette.textPrimary.opacity(0.09).contentShape(Rectangle())
                        .onTapGesture { showingPanel = false }
                        .transition(.opacity)
                    inspector
                        .zIndex(1)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .allowsHitTesting(showingPanel)
            .interactionMotion(showingPanel ? LocalMotion.panel : LocalMotion.release, value: showingPanel)
        }
        .foregroundStyle(XDialPalette.textPrimary)
        .tint(XDialPalette.accent)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.colorScheme, scheme ?? systemScheme)
        .preferredColorScheme(scheme)
        .sheet(isPresented: $adding) { ManualNode(model: model).dashboardEntrance() }
        .sheet(isPresented: $model.showVPNLogin) { VPNLogin(model: model).dashboardEntrance() }
        .onChange(of: model.useTUN) { _, _ in model.message = nil }
        .onChange(of: model.includeAI) { _, _ in if section == .routes { query = "" } }
        .onChange(of: model.mode) { _, _ in model.message = nil; query = "" }
        .onChange(of: section) { _, _ in query = ""; showingPanel = false }
        .background {
            Button("搜索") {
                showingPanel = false
                if section == .home { section = .routes }
                searching = true
            }.keyboardShortcut("f").hidden()
        }
        .task(id: sampling ? model.diagnosticTransaction : nil) {
            traffic = LocalTraffic()
            guard sampling, model.running else { return }
            while !Task.isCancelled {
                now = Date()
                if let snapshot = model.trafficSnapshot() {
                    traffic.sample(snapshot, at: ProcessInfo.processInfo.systemUptime)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private var inspector: some View {
        LocalInspector(model: model, adding: $adding, dismiss: { showingPanel = false })
            .frame(width: 376)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(XDialPalette.canvas)
                    .shadow(color: XDialPalette.textPrimary.opacity(0.09), radius: 15, y: 4)
            }
            .padding(12)
            .background {
                Button("关闭网络控制") { showingPanel = false }.keyboardShortcut(.cancelAction).hidden()
            }
    }

    private var navigation: some View {
        VStack(spacing: 10) {
            Image(nsImage: Self.dial).resizable().frame(width: 43, height: 43)
                .padding(.top, 40).padding(.bottom, 16).accessibilityHidden(true)
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                RailButton(symbol: tab.item.symbol, title: tab.item.title, label: tab.rawValue,
                           active: section == tab, indicator: tabIndicator) { section = tab }
            }
            Spacer()
            RailButton(symbol: "slider.horizontal.3", title: "控制", label: "网络控制",
                       active: showingPanel, action: toggleInspector)
                .padding(.bottom, 22)
        }
        .interactionMotion(LocalMotion.selection, value: section)
        .frame(width: 80)
        .background(XDialPalette.surface)
        .overlay(alignment: .trailing) { Rectangle().fill(XDialPalette.divider.opacity(0.7)).frame(width: 1) }
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            if section == .home {
                Text("XDial").font(.system(size: 19, weight: .bold, design: .rounded))
                Rectangle().fill(XDialPalette.divider).frame(width: 1, height: 15).padding(.horizontal, 7)
                Button(action: toggleInspector) {
                    HStack(spacing: 6) {
                        Image(systemName: model.useTUN ? "network" : "desktopcomputer")
                        Text(model.takeoverTitle)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(XDialPalette.textSecondary)
                }.buttonStyle(LocalPressStyle()).help(model.proxySummary)
                Spacer()
                if model.mode == .automatic {
                    if model.pendingLogin != nil {
                        Button("登录公司 VPN") { model.showVPNLogin = true }.buttonStyle(LocalActionStyle())
                    }
                    if model.hasWiFiRules && (model.wifiAccess == .permissionRequired || model.wifiAccess == .denied) {
                        Button("开启 Wi-Fi 自动识别") { model.requestWiFiAccess() }
                            .buttonStyle(LocalActionStyle()).help("macOS 需要位置权限才能读取 Wi-Fi 名称")
                    }
                    LocalIconButton(symbol: "arrow.clockwise", label: "重新检测出口") { model.requestSurvey() }
                }
            } else {
                Text(section.rawValue).font(.system(size: 18, weight: .bold))
                    .contentTransition(.opacity).interactionMotion(LocalMotion.hover, value: section)
                Spacer(minLength: 0)
                search
                Spacer(minLength: 0)
                LocalPowerButton(model: model, compact: true)
                LocalIconButton(symbol: "chart.xyaxis.line", label: stats ? "隐藏流量概览" : "显示流量概览",
                                active: stats) { stats.toggle() }
            }
            LocalIconButton(symbol: (scheme ?? systemScheme) == .dark ? "sun.max" : "moon",
                            label: "切换外观") {
                appearance = (scheme ?? systemScheme) == .dark ? "light" : "dark"
            }.contextMenu {
                Button("跟随系统") { appearance = "system" }
                Button("浅色") { appearance = "light" }
                Button("深色") { appearance = "dark" }
            }
            LocalIconButton(symbol: pinned ? "pin.fill" : "pin",
                            label: pinned ? "取消置顶" : "窗口置顶", active: pinned) {
                pinned.toggle()
                setPinned(pinned)
            }
            LocalIconButton(symbol: "sidebar.right", label: showingPanel ? "隐藏网络控制" : "显示网络控制",
                            active: showingPanel, action: toggleInspector)
        }.frame(height: 58)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(XDialPalette.textSecondary)
            TextField(section.prompt(for: model.mode, includeAI: model.includeAI), text: $query)
                .focused($searching).textFieldStyle(.plain)
                .onExitCommand { query = ""; searching = false }
            Button {
                if !query.isEmpty { query = "" }
                searching = true
            } label: {
                if query.isEmpty {
                    Text("⌘F").font(.caption).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(XDialPalette.canvas, in: RoundedRectangle(cornerRadius: 4))
                } else { Image(systemName: "xmark.circle.fill") }
            }
            .buttonStyle(LocalPressStyle()).foregroundStyle(XDialPalette.textSecondary)
            .accessibilityLabel(query.isEmpty ? "搜索" : "清空搜索")
        }
        .interactionMotion(LocalMotion.hover, value: query.isEmpty)
        .font(.system(size: 12)).padding(.horizontal, 12).frame(minWidth: 192, idealWidth: 284, maxWidth: 310).frame(height: 32)
        .background(XDialPalette.surface, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(searching ? XDialPalette.accent : XDialPalette.divider)
                .interactionMotion(LocalMotion.hover, value: searching)
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: EmptyView()
        case .routes:
            LocalRoutes(model: model, query: query, showControls: { showingPanel = true }).dashboardEntrance()
        case .usage:
            UsageDashboard(history: model.usage, query: query, clear: model.clearUsage)
                .onAppear { model.collectUsage() }.dashboardEntrance()
        case .latency:
            ServiceComparison(state: model, dashboardQuery: query).id(model.selectedID).dashboardEntrance()
        case .log:
            ConnectionHistory(state: model, dashboardQuery: query).dashboardEntrance()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
            Text(model.takeoverTitle)
            Text(model.address).monospacedDigit().textSelection(.enabled)
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(model.statusColor).frame(width: 6, height: 6)
                Text(model.statusTitle)
            }.help(model.proxySummary)
            if stats, let start = model.startedAt {
                let sum = LocalTraffic.quantity(Double(traffic.totals.downloadBytes) + Double(traffic.totals.uploadBytes))
                Label("\(sum.value) \(sum.unit)", systemImage: "arrow.up.arrow.down")
                Label(LocalTraffic.clock(now.timeIntervalSince(start)), systemImage: "clock").monospacedDigit()
            }
        }
        .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
        .padding(.horizontal, 6).frame(height: 38)
    }
}

private struct RailButton: View {
    let symbol: String
    let title: String
    let label: String
    let active: Bool
    var indicator: Namespace.ID? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(height: 21)
                Text(title).font(.system(size: 11, weight: active ? .semibold : .medium))
            }
            .frame(width: 54, height: 56)
            .foregroundStyle(active ? XDialPalette.selection : XDialPalette.textSecondary)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if active, let indicator {
                    shape.fill(XDialPalette.selection.opacity(0.1))
                        .matchedGeometryEffect(id: "tab", in: indicator)
                } else {
                    shape.fill(active ? XDialPalette.selection.opacity(0.1) : hover ? XDialPalette.canvas : Color.clear)
                }
            }
            .contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle(scale: 0.94))
            .interactionMotion(LocalMotion.hover, value: hover)
            .onHover { hover = $0 }.help(label)
            .accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct FormHeader: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            DashboardIcon(symbol: symbol, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .bold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
            }
        }
    }
}

private struct FormRow<Field: View>: View {
    let name: String
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(spacing: 14) {
            Text(name).frame(width: 68, alignment: .leading).foregroundStyle(XDialPalette.textSecondary)
            field().textFieldStyle(.plain).labelsHidden().accessibilityLabel(name)
        }.font(.system(size: 13)).frame(height: 42)
    }
}

private struct VPNLogin: View {
    @ObservedObject var model: LocalProxyModel
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FormHeader(symbol: "lock.shield", title: "连接公司 VPN", subtitle: model.loginScenario?.name ?? "公司网络")
            VStack(spacing: 0) {
                FormRow(name: "公司账号") { TextField("公司账号", text: $username, prompt: Text("输入公司账号")) }
                LocalDivider()
                FormRow(name: "密码") { SecureField("密码", text: $password, prompt: Text("输入密码")) }
            }.padding(.horizontal, 18).padding(.vertical, 4).dashboardCard()
            DashboardNote(text: model.mode == .automatic ?
                 "仅在本次运行会话内用于公司 VPN 自动切换，停止后清除。连接后，本机其他进程也可通过此端口访问公司网络。" :
                 "仅用于本次 VPN 连接。连接后，本机其他进程也可以通过此端口访问公司网络。")
            HStack {
                Spacer()
                Button("取消") { model.showVPNLogin = false }.buttonStyle(LocalActionStyle()).keyboardShortcut(.cancelAction)
                Button("连接") {
                    model.connect(username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                    password = ""
                }
                .buttonStyle(LocalActionStyle(prominent: true)).keyboardShortcut(.defaultAction)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(24).frame(width: 460)
        .background(XDialPalette.canvas)
        .tint(XDialPalette.accent)
    }
}

private struct ManualNode: View {
    @ObservedObject var model: LocalProxyModel
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var port = "1080"
    @State private var username = ""
    @State private var password = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FormHeader(symbol: "network", title: "添加 SOCKS5 上游", subtitle: "MyIP 代理线路")
            VStack(spacing: 0) {
                FormRow(name: "服务器") { TextField("服务器", text: $server, prompt: Text("域名或 IP 地址")) }
                LocalDivider()
                FormRow(name: "端口") { TextField("端口", text: $port) }
                LocalDivider()
                FormRow(name: "用户名") { TextField("用户名", text: $username, prompt: Text("可选")) }
                LocalDivider()
                FormRow(name: "密码") { SecureField("密码", text: $password, prompt: Text("可选")) }
            }.padding(.horizontal, 18).padding(.vertical, 4).dashboardCard()
            Text(invalid ? "请检查地址和端口。用户名和密码需同时填写或同时留空。" : "仅本次运行有效，退出后需重新添加。")
                .foregroundStyle(invalid ? XDialPalette.danger : XDialPalette.textSecondary).font(.caption)
                .contentTransition(.opacity).interactionMotion(LocalMotion.release, value: invalid)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(LocalActionStyle()).keyboardShortcut(.cancelAction)
                Button("使用线路") {
                    let node = Line(id: "manual", name: "SOCKS5", type: "socks",
                                    socksServer: server.trimmingCharacters(in: .whitespacesAndNewlines),
                                    socksPort: Int(port) ?? 0, socksUsername: username, socksPassword: password)
                    if model.install([node], source: "手动添加") { dismiss() } else { invalid = true }
                }.buttonStyle(LocalActionStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 460)
        .background(XDialPalette.canvas)
        .tint(XDialPalette.accent)
    }
}

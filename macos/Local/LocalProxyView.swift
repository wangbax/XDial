import SwiftUI

private enum DashboardTab: String, CaseIterable {
    case home = "网络概览", routes = "分流规则", latency = "AI 测速", log = "连接日志"

    var item: (symbol: String, title: String) {
        switch self {
        case .home: ("rectangle.grid.2x2.fill", "概览")
        case .routes: ("arrow.triangle.branch", "分流")
        case .latency: ("gauge.with.dots.needle.50percent", "测速")
        case .log: ("list.bullet.rectangle", "日志")
        }
    }

    func prompt(for model: AccessMode, includeAI: Bool) -> String {
        switch self {
        case .routes where model == .myIP: "搜索线路、服务器或端口"
        case .routes where model == .company && !includeAI: "搜索公司场景"
        case .home, .routes: "搜索服务、域名或出口"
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
    @AppStorage("dashboardShowControls") private var controls = true
    @AppStorage("dashboardAppearance") private var appearance = "light"

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private var sampling: Bool { section == .home || stats }
    private var inspectorOpen: Bool { section == .home ? showingPanel : controls }

    private func toggleInspector() {
        if section == .home { showingPanel.toggle() } else { controls.toggle() }
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation
            VStack(spacing: 0) {
                titleBar
                if let message = model.message {
                    HStack {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(XDialPalette.warning)
                            .textSelection(.enabled).lineLimit(3).help(message)
                        Spacer()
                        LocalIconButton(symbol: "xmark", label: "关闭提示") { model.message = nil }
                    }.padding(.horizontal, 12).padding(.vertical, 4).localSurface().padding(.bottom, 8)
                }
                if section == .home {
                    DaylightOverview(model: model, traffic: traffic, now: now,
                                     showRules: { section = .routes }, showControls: { showingPanel = true })
                } else {
                    if stats { LocalOverview(model: model, traffic: traffic, now: now).padding(.bottom, 8) }
                    HStack(alignment: .top, spacing: 0) {
                        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        if controls {
                            Rectangle().fill(XDialPalette.divider).frame(width: 1)
                            LocalInspector(model: model, adding: $adding).frame(width: 282)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .localSurface()
                    footer
                }
            }
            .padding(.horizontal, section == .home ? 24 : 12)
        }
        .frame(minWidth: 860, minHeight: 566)
        .background(LinearGradient(colors: [XDialPalette.elevated, XDialPalette.canvas],
                                   startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(showingPanel)
        .overlay {
            if section == .home && showingPanel {
                ZStack(alignment: .trailing) {
                    XDialPalette.textPrimary.opacity(0.09).contentShape(Rectangle())
                        .onTapGesture { showingPanel = false }
                    LocalInspector(model: model, adding: $adding, dismiss: { showingPanel = false })
                        .frame(width: 320)
                        .background {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(XDialPalette.surface)
                                .shadow(color: XDialPalette.textPrimary.opacity(0.09), radius: 15, y: 4)
                        }
                        .padding(12)
                        .background {
                            Button("关闭网络控制") { showingPanel = false }.keyboardShortcut(.cancelAction).hidden()
                        }
                }
            }
        }
        .foregroundStyle(XDialPalette.textPrimary)
        .tint(XDialPalette.accent)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.colorScheme, scheme ?? systemScheme)
        .preferredColorScheme(scheme)
        .sheet(isPresented: $adding) { ManualNode(model: model) }
        .sheet(isPresented: $model.showVPNLogin) { VPNLogin(model: model) }
        .onChange(of: model.useTUN) { _, _ in model.message = nil }
        .onChange(of: model.includeAI) { _, _ in if section == .routes { query = "" } }
        .onChange(of: model.mode) { _, _ in model.message = nil; query = "" }
        .onChange(of: section) { _, _ in query = ""; showingPanel = false }
        .background {
            Button("搜索") {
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

    private var navigation: some View {
        VStack(spacing: 10) {
            Image(nsImage: Self.dial).resizable().frame(width: 43, height: 43)
                .padding(.top, 40).padding(.bottom, 16).accessibilityHidden(true)
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                RailButton(symbol: tab.item.symbol, title: tab.item.title, label: tab.rawValue,
                           active: section == tab) { section = tab }
            }
            Spacer()
            RailButton(symbol: "slider.horizontal.3", title: "控制", label: "网络控制",
                       active: inspectorOpen, action: toggleInspector)
                .padding(.bottom, 22)
        }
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
                }.buttonStyle(.plain).help(model.proxySummary)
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
                Text(section.rawValue).font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 0)
                search
                Spacer(minLength: 0)
                if !controls { LocalPowerButton(model: model, compact: true) }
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
            LocalIconButton(symbol: "sidebar.right", label: inspectorOpen ? "隐藏网络控制" : "显示网络控制",
                            active: inspectorOpen, action: toggleInspector)
        }.frame(height: section == .home ? 58 : 51)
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
            .buttonStyle(.plain).foregroundStyle(XDialPalette.textSecondary)
            .accessibilityLabel(query.isEmpty ? "搜索" : "清空搜索")
        }
        .font(.system(size: 12)).padding(.horizontal, 9).frame(width: 288, height: 27)
        .background(XDialPalette.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(searching ? XDialPalette.accent : XDialPalette.divider)
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: EmptyView()
        case .routes:
            LocalRoutes(model: model, query: query)
        case .latency:
            ScrollView {
                ServiceComparison(state: model, dashboardQuery: query)
                    .id(model.selectedID)
                    .buttonStyle(LocalActionStyle()).padding(15)
            }
        case .log:
            ConnectionHistory(state: model, dashboardQuery: query).padding(12)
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
            if model.running && stats {
                Label("每秒刷新", systemImage: "arrow.triangle.2.circlepath")
            }
            Text("⌘F 搜索")
            Text("⌘W 关闭面板")
        }
        .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
        .padding(.horizontal, 6).frame(height: 28)
    }
}

private struct RailButton: View {
    let symbol: String
    let title: String
    let label: String
    let active: Bool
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
            .background(active ? XDialPalette.selection.opacity(0.1) : hover ? XDialPalette.canvas : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(label)
            .accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct VPNLogin: View {
    @ObservedObject var model: LocalProxyModel
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("连接公司 VPN", systemImage: "lock.shield").font(.title3.bold())
            Text(model.loginScenario?.name ?? "").foregroundStyle(XDialPalette.textSecondary)
            Form {
                TextField("公司账号", text: $username)
                SecureField("密码", text: $password)
            }
            Text(model.mode == .automatic ?
                 "仅在本次运行会话内用于公司 VPN 自动切换，停止后清除。连接后，本机其他进程也可通过此端口访问公司网络。" :
                 "仅用于本次 VPN 连接。连接后，本机其他进程也可以通过此端口访问公司网络。")
                .font(.caption).foregroundStyle(XDialPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { model.showVPNLogin = false }.keyboardShortcut(.cancelAction)
                Button("连接") {
                    model.connect(username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                    password = ""
                }
                .keyboardShortcut(.defaultAction)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(22).frame(width: 420)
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
            Text("添加 SOCKS5 上游").font(.title3.bold())
            Form {
                TextField("服务器", text: $server, prompt: Text("域名或 IP 地址"))
                TextField("端口", text: $port)
                TextField("用户名", text: $username, prompt: Text("可选"))
                SecureField("密码", text: $password, prompt: Text("可选"))
            }
            Text(invalid ? "请检查地址和端口。用户名和密码需同时填写或同时留空。" : "仅本次运行有效，退出后需重新添加。")
                .foregroundStyle(invalid ? XDialPalette.danger : XDialPalette.textSecondary).font(.caption)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用线路") {
                    let node = Line(id: "manual", name: "SOCKS5", type: "socks",
                                    socksServer: server.trimmingCharacters(in: .whitespacesAndNewlines),
                                    socksPort: Int(port) ?? 0, socksUsername: username, socksPassword: password)
                    if model.install([node], source: "手动添加") { dismiss() } else { invalid = true }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 420)
        .background(XDialPalette.canvas)
        .tint(XDialPalette.accent)
    }
}

import SwiftUI

private enum DashboardTab: String, CaseIterable {
    case routes = "分流规则", latency = "AI 测速", log = "连接日志"

    var prompt: String {
        switch self {
        case .routes: "搜索服务、域名或出口"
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
    @State private var section = DashboardTab.routes
    @State private var adding = false
    @State private var pinned = false
    @State private var query = ""
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("dashboardShowStats") private var stats = true
    @AppStorage("dashboardShowControls") private var controls = true
    @AppStorage("dashboardAppearance") private var appearance = "system"

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private var statusColor: Color {
        if model.connecting { return XDialPalette.progress }
        if !model.running { return XDialPalette.textSecondary }
        if model.requiresVPN && !model.vpnReady { return XDialPalette.warning }
        return model.systemProxyActive || model.useTUN ? XDialPalette.success : XDialPalette.proxyOnly
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            navigation
            if stats {
                LocalOverview(model: model).padding(.bottom, 8)
            }
            if let message = model.message {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(XDialPalette.warning)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    LocalIconButton(symbol: "xmark", label: "关闭提示") { model.message = nil }
                }.padding(.horizontal, 12).padding(.vertical, 4).localSurface().padding(.bottom, 8)
            }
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
        .padding(.horizontal, 9)
        .frame(minWidth: 860, minHeight: 566)
        .background(XDialPalette.canvas)
        .foregroundStyle(XDialPalette.textPrimary)
        .tint(XDialPalette.accent)
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(scheme)
        .sheet(isPresented: $adding) { ManualNode(model: model) }
        .sheet(isPresented: $model.showVPNLogin) { VPNLogin(model: model) }
        .onChange(of: model.useTUN) { _, _ in model.message = nil }
        .onChange(of: model.includeAI) { _, _ in if section == .routes { query = "" } }
        .onChange(of: model.mode) { _, _ in model.message = nil; query = "" }
        .onChange(of: section) { _, _ in query = ""; searching = false }
    }

    private var titleBar: some View {
        ZStack {
            HStack(spacing: 7) {
                Image(nsImage: Self.dial).resizable().frame(width: 23, height: 23)
                Text("XDial").font(.system(size: 14, weight: .bold))
                Spacer()
                LocalIconButton(symbol: systemScheme == .dark ? "sun.max" : "moon",
                                label: "切换外观") {
                    appearance = systemScheme == .dark ? "light" : "dark"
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
            }.padding(.leading, 69)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(XDialPalette.textSecondary)
                TextField(searchPrompt, text: $query)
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
            .font(.system(size: 12)).padding(.horizontal, 9).frame(width: 322, height: 27)
            .background(XDialPalette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(searching ? XDialPalette.accent : XDialPalette.divider)
            }
            .background {
                Button("搜索") { searching = true }.keyboardShortcut("f").hidden()
            }
        }.frame(height: 39)
    }

    private var searchPrompt: String {
        if section == .routes {
            if model.mode == .myIP { return "搜索线路、服务器或端口" }
            if model.mode == .company && !model.includeAI { return "搜索公司场景" }
        }
        return section.prompt
    }

    private var navigation: some View {
        HStack(spacing: 5) {
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                let active = section == tab
                Button { section = tab } label: {
                    Text(tab.rawValue).font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? XDialPalette.textPrimary : XDialPalette.textSecondary)
                        .padding(.horizontal, 12).frame(height: 34)
                        .overlay(alignment: .bottom) {
                            if active {
                                Capsule().fill(XDialPalette.selection).frame(height: 3).padding(.horizontal, 11)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(model.statusTitle).font(.system(size: 12, weight: .medium))
            }.foregroundStyle(statusColor).help(model.proxySummary)
            if !controls { LocalPowerButton(model: model, compact: true) }
            Rectangle().fill(XDialPalette.divider).frame(width: 1, height: 16).padding(.horizontal, 6)
            LocalIconButton(symbol: "chart.xyaxis.line", label: stats ? "隐藏流量概览" : "显示流量概览",
                            active: stats) { stats.toggle() }
            LocalIconButton(symbol: "sidebar.right", label: controls ? "隐藏网络控制" : "显示网络控制",
                            active: controls) { controls.toggle() }
        }.padding(.bottom, 5)
    }

    @ViewBuilder private var content: some View {
        switch section {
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
            Text(model.useTUN ? "TUN 模式" : model.systemProxyActive || model.linked ? "系统代理" : "本机代理")
            Text(model.address).monospacedDigit().textSelection(.enabled)
            Spacer()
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

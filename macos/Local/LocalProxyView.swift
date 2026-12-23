import SwiftUI

struct LocalProxyView: View {
    // Launch Services may still return the previous icon just after an update.
    private static let dial: NSImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    @ObservedObject var model: LocalProxyModel
    @State private var section = 0
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: Self.dial).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("XDial").font(.title2.bold())
                        let status = model.running && model.requiresVPN && !model.vpnReady ? XDialPalette.warning : (model.running ? XDialPalette.proxyOnly : XDialPalette.textSecondary)
                        HStack(spacing: 5) {
                            Circle().fill(status).frame(width: 6, height: 6)
                            Text(model.statusTitle)
                        }
                        .font(.caption.bold()).foregroundStyle(status)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(status.opacity(0.11), in: Capsule())
                    }
                    Text(model.proxySummary)
                        .foregroundStyle(XDialPalette.textSecondary).font(.callout)
                }
                Spacer()
                Button(model.actionTitle) {
                    model.running ? model.stop() : model.start()
                }
                .buttonStyle(LocalActionStyle(prominent: true))
                .disabled(model.applyingProxy || (!model.running && !model.canStart))
            }

            HStack(spacing: 12) {
                Text("接管方式").fontWeight(.medium)
                LocalSegments(title: "接管方式", selection: $model.useTUN,
                              choices: [(false, model.linked ? "系统代理" : "本机代理"), (true, "TUN 模式")],
                              prominent: true)
                    .frame(width: 226)
                    .disabled(model.locked)
                Spacer()
                if model.useTUN {
                    Label("TCP · UDP · DNS", systemImage: "network")
                        .font(.callout).foregroundStyle(XDialPalette.textSecondary)
                } else {
                    Toggle("系统代理联动", isOn: Binding(get: { model.linked }, set: model.setProxyLink))
                        .toggleStyle(.switch).controlSize(.small)
                        .disabled(model.applyingProxy || model.connecting || (!model.running && !model.linked))
                        .help("启动后可联动已经指向本机地址的 HTTP、HTTPS 和 SOCKS 代理。关闭联动后可更改端口。")
                }
            }

            HStack {
                Text("本机地址").foregroundStyle(XDialPalette.textSecondary)
                HStack(spacing: 0) {
                    Text("127.0.0.1:")
                    if model.locked || model.linked {
                        Text(model.portText)
                    } else {
                        TextField("端口", text: $model.portText).frame(width: 62)
                    }
                }
                .monospaced().fontWeight(.semibold).foregroundStyle(XDialPalette.accent)
                .textSelection(.enabled)
                Spacer()
                Button("复制 SOCKS5h") { model.copyAddress("socks5h") }
                Button("复制 HTTP") { model.copyAddress("http") }
            }
            .buttonStyle(LocalActionStyle())
            .padding(12).localSurface()

            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(XDialPalette.warning)
            }

            LocalSegments(title: "查看", selection: $section,
                          choices: [(0, "网络设置"), (1, "AI 测速"), (2, "连接日志")], prominent: true)
                .frame(width: 310)

            Group {
                switch section {
                case 1: ServiceComparison(state: model).buttonStyle(LocalActionStyle())
                case 2: ConnectionHistory(state: model)
                default: ScrollView { routing.padding(.bottom, 4) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(XDialPalette.divider).frame(height: 1)
            Text(model.useTUN ? "已配置的系统代理联动在 TUN 模式下暂停。本机端口仍可用，已有更具体的网络路由优先。" : "HTTP 和 HTTPS 均可用 HTTP 代理地址。使用 SOCKS5 时请启用代理端 DNS，确保能按域名分流。")
                .font(.caption).foregroundStyle(XDialPalette.textSecondary)
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 600)
        .background(XDialPalette.canvas)
        .foregroundStyle(XDialPalette.textPrimary)
        .tint(XDialPalette.accent)
        .sheet(isPresented: $adding) { ManualNode(model: model) }
        .sheet(isPresented: $model.showVPNLogin) { VPNLogin(model: model) }
        .onChange(of: model.useTUN) { _, _ in model.message = nil }
        .onChange(of: model.mode) { _, _ in model.message = nil }
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LocalSegments(title: "接入方式", selection: $model.mode,
                              choices: model.scenarios.isEmpty ? [(.ai, "AI 分流"), (.myIP, "MyIP 代理")] :
                                [(.ai, "AI 分流"), (.myIP, "MyIP 代理"), (.company, "公司网络")])
                    .frame(width: model.scenarios.isEmpty ? 240 : 352)
                    .disabled(model.locked)
                Spacer()
                if model.locked { Text("停止后可切换接入方式").font(.caption).foregroundStyle(XDialPalette.textSecondary) }
            }
            if model.mode == .company {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("公司场景", selection: $model.scenarioID) {
                            ForEach(model.scenarios) { choice in
                                Text(choice.name + (choice.vpn ? " · VPN" : " · 无需 VPN")).tag(choice.id)
                            }
                        }
                        .frame(maxWidth: 390)
                        Spacer()
                        Toggle("同时启用 AI 分流", isOn: $model.includeAI)
                            .toggleStyle(.switch).controlSize(.small)
                    }
                    if let choice = model.currentScenario {
                        let label = choice.vpn ? "通过公司 VPN 访问内网" : "此场景不连接 VPN"
                        Text("\(label) · \(choice.rules) 组场景规则" + (model.includeAI ? " · 其余请求遵循公司场景" : ""))
                            .font(.caption).foregroundStyle(XDialPalette.textSecondary)
                    }
                }
                .padding(12).localSurface().disabled(model.locked)
            }
            if model.needsUpstream { proxySettings }
            Text(model.locked
                 ? "关闭面板后，代理仍在菜单栏运行。"
                 : "仅保存端口、分流和联动选择。下次打开时重新读取 v2rayN 配置，无需运行 v2rayN。")
                .font(.caption).foregroundStyle(XDialPalette.textSecondary)
        }
    }

    @ViewBuilder
    private var proxySettings: some View {
        HStack {
            Text("MyIP 线路").font(.headline)
            if let line = model.upstream {
                Text(model.source).font(.caption).foregroundStyle(XDialPalette.textSecondary)
                Text("\(line.socksServer) · \(String(line.socksPort))").font(.callout.monospaced())
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer()
            Menu("选择线路") {
                if model.nodes.count > 1 {
                    ForEach(model.nodes) { node in
                        Button {
                            if !model.select(node) { model.message = "线路不可用。" }
                        } label: {
                            if model.selectedID == node.id {
                                Label(node.name, systemImage: "checkmark")
                            } else {
                                Text(node.name)
                            }
                        }
                    }
                    Divider()
                }
                Button("重新读取 v2rayN") { model.readV2Ray() }
                Button("从文件导入…") { model.chooseFile() }
                Button("手动添加 SOCKS5…") { adding = true }
            }
            .menuStyle(.borderlessButton)
            .tint(model.locked ? XDialPalette.disabled : XDialPalette.accent)
            .fixedSize().disabled(model.locked)
        }

        if model.mode == .myIP && model.upstream != nil {
            Label("发往本机端口的所有请求都走 MyIP。", systemImage: "network")
                .frame(maxWidth: .infinity, alignment: .leading).padding(16).localSurface()
        } else if let scene = model.scene {
            VStack(spacing: 0) {
                ForEach(scene.bindings.indices, id: \.self) { index in
                    if let rule = model.profile.ruleSets.first(where: { $0.id == scene.bindings[index].ruleSetID }) {
                        routeRow(rule.name, rule.domains.joined(separator: "  ·  "), index)
                        if index != scene.bindings.indices.last || model.mode == .ai {
                            Rectangle().fill(XDialPalette.divider.opacity(0.65)).frame(height: 1)
                        }
                    }
                }
                if model.mode == .ai { routeRow("其他请求", "未命中上述规则的域名和 IP 地址", nil) }
            }
            .padding(.horizontal, 14)
            .localSurface()
        } else {
            ContentUnavailableView("请选择上游线路", systemImage: "network",
                                   description: Text("支持 v2rayN 的 Xray 配置和 SOCKS5 分享链接文件。"))
        }
    }

    private func routeRow(_ title: String, _ domains: String, _ index: Int?) -> some View {
        HStack(spacing: 12) {
            Text(title).fontWeight(.medium).frame(width: 78, alignment: .leading)
            Text(domains).foregroundStyle(XDialPalette.textSecondary).lineLimit(1).truncationMode(.tail).help(domains)
            Spacer(minLength: 0)
            LocalSegments(title: title, selection: model.route(index),
                          choices: [("direct", "直连"), ("local", "MyIP")])
                .frame(width: 174)
                .disabled(model.locked)
        }
        .frame(height: 48)
    }
}

private struct VPNLogin: View {
    @ObservedObject var model: LocalProxyModel
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("连接公司 VPN", systemImage: "lock.shield").font(.title3.bold())
            Text(model.currentScenario?.name ?? "").foregroundStyle(XDialPalette.textSecondary)
            Form {
                TextField("公司账号", text: $username)
                SecureField("密码", text: $password)
            }
            Text("仅用于本次 VPN 连接。连接后，本机其他进程也可以通过此端口访问公司网络。")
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

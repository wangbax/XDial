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
                        Text("XDial Local").font(.title2.bold())
                        let status = model.running ? XDialPalette.proxyOnly : XDialPalette.textSecondary
                        HStack(spacing: 5) {
                            Circle().fill(status).frame(width: 6, height: 6)
                            Text(model.running ? "本机代理运行中" : "未启动")
                        }
                        .font(.caption.bold()).foregroundStyle(status)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(status.opacity(0.11), in: Capsule())
                    }
                    Text("仅处理发往本机端口的请求，保留现有系统代理。")
                        .foregroundStyle(XDialPalette.textSecondary).font(.callout)
                }
                Spacer()
                Button(model.running ? "停止代理" : "启动代理") {
                    model.running ? model.stop() : model.start()
                }
                .buttonStyle(LocalActionStyle(prominent: true))
                .disabled(model.upstream == nil)
            }

            HStack {
                Text("本机地址").foregroundStyle(XDialPalette.textSecondary)
                HStack(spacing: 0) {
                    Text("127.0.0.1:")
                    if model.running {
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
                          choices: [(0, "分流设置"), (1, "AI 测速"), (2, "连接日志")], prominent: true)
                .frame(width: 310)

            Group {
                switch section {
                case 1: ServiceComparison(state: model).buttonStyle(LocalActionStyle())
                case 2: ConnectionHistory(state: model)
                default: routing
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(XDialPalette.divider).frame(height: 1)
            Text("HTTP 和 HTTPS 均可用 HTTP 代理地址。使用 SOCKS5 时请启用代理端 DNS，确保能按域名分流。")
                .font(.caption).foregroundStyle(XDialPalette.textSecondary)
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 570)
        .background(XDialPalette.canvas)
        .foregroundStyle(XDialPalette.textPrimary)
        .tint(XDialPalette.accent)
        .sheet(isPresented: $adding) { ManualNode(model: model) }
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("上游线路").font(.headline)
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
                .tint(model.running ? XDialPalette.disabled : XDialPalette.accent)
                .fixedSize().disabled(model.running)
            }

            if let scene = model.scene {
                VStack(spacing: 0) {
                    ForEach(scene.bindings.indices, id: \.self) { index in
                        if let rule = model.profile.ruleSets.first(where: { $0.id == scene.bindings[index].ruleSetID }) {
                            routeRow(rule.name, rule.domains.joined(separator: "  ·  "), index)
                            Rectangle().fill(XDialPalette.divider.opacity(0.65)).frame(height: 1)
                        }
                    }
                    routeRow("其他请求", "未命中上述规则的域名和 IP 地址", nil)
                }
                .padding(.horizontal, 14)
                .localSurface()
                Text(model.running
                     ? "停止代理后可更换上游和分流设置。关闭窗口后，代理仍在菜单栏运行。"
                     : "只保存端口和分流选择。上游凭据只在内存中使用，重新打开时会尝试读取 v2rayN。")
                    .font(.caption).foregroundStyle(XDialPalette.textSecondary)
            } else {
                ContentUnavailableView("请选择上游线路", systemImage: "network",
                                       description: Text("支持 v2rayN 的 Xray 配置和 SOCKS5 分享链接文件。"))
            }
        }
    }

    private func routeRow(_ title: String, _ domains: String, _ index: Int?) -> some View {
        HStack(spacing: 12) {
            Text(title).fontWeight(.medium).frame(width: 78, alignment: .leading)
            Text(domains).foregroundStyle(XDialPalette.textSecondary).lineLimit(1).truncationMode(.tail).help(domains)
            Spacer(minLength: 0)
            LocalSegments(title: title, selection: model.route(index),
                          choices: [("direct", "直连"), ("local", "SOCKS5")])
                .frame(width: 174)
                .disabled(model.running)
        }
        .frame(height: 48)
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

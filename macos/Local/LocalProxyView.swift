import SwiftUI

struct LocalProxyView: View {
    @ObservedObject var model: LocalProxyModel
    @State private var section = 0
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("XDial Local").font(.title2.bold())
                        Label(model.running ? "本机代理运行中" : "未启动", systemImage: "circle.fill")
                            .font(.caption.bold()).foregroundStyle(model.running ? XDialPalette.proxyOnly : XDialPalette.textSecondary)
                    }
                    Text("仅处理发往本机端口的请求，保留现有系统代理。")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Button(model.running ? "停止代理" : "启动代理") {
                    model.running ? model.stop() : model.start()
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
                .tint(model.running ? XDialPalette.proxyOnly : XDialPalette.primaryAction)
                .disabled(model.upstream == nil)
            }

            HStack {
                Text("本机地址").foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    Text("127.0.0.1:")
                    if model.running {
                        Text(model.portText)
                    } else {
                        TextField("端口", text: $model.portText).frame(width: 62)
                    }
                }
                .monospaced().textSelection(.enabled)
                Spacer()
                Button("复制 SOCKS5h") { model.copyAddress("socks5h") }
                Button("复制 HTTP") { model.copyAddress("http") }
            }
            .padding(12).background(XDialPalette.surface, in: RoundedRectangle(cornerRadius: 10))

            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(XDialPalette.warning)
            }

            Picker("查看", selection: $section) {
                Text("分流设置").tag(0)
                Text("AI 测速").tag(1)
                Text("连接日志").tag(2)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 310)

            Group {
                switch section {
                case 1: ServiceComparison(state: model)
                case 2: ConnectionHistory(state: model)
                default: routing
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            Text("HTTP 和 HTTPS 均可用 HTTP 代理地址。使用 SOCKS5 时请启用代理端 DNS，确保能按域名分流。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 570)
        .background(XDialPalette.canvas)
        .tint(XDialPalette.accent)
        .sheet(isPresented: $adding) { ManualNode(model: model) }
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("上游线路").font(.headline)
                if let line = model.upstream {
                    Text(model.source).font(.caption).foregroundStyle(.secondary)
                    Text("\(line.socksServer) · \(line.socksPort)").font(.callout.monospaced())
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
                .fixedSize().disabled(model.running)
            }

            if let scene = model.scene {
                VStack(spacing: 0) {
                    ForEach(scene.bindings.indices, id: \.self) { index in
                        if let rule = model.profile.ruleSets.first(where: { $0.id == scene.bindings[index].ruleSetID }) {
                            routeRow(rule.name, rule.domains.joined(separator: "  ·  "), index)
                            Divider()
                        }
                    }
                    routeRow("其他请求", "未命中上述规则的域名和 IP 地址", nil)
                }
                .padding(.horizontal, 14)
                .background(XDialPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                Text(model.running
                     ? "停止代理后可更换上游和分流设置。关闭窗口后，代理仍在菜单栏运行。"
                     : "只保存端口和分流选择。上游凭据只在内存中使用，重新打开时会尝试读取 v2rayN。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ContentUnavailableView("请选择上游线路", systemImage: "network",
                                       description: Text("支持 v2rayN 的 Xray 配置和 SOCKS5 分享链接文件。"))
            }
        }
    }

    private func routeRow(_ title: String, _ domains: String, _ index: Int?) -> some View {
        HStack(spacing: 12) {
            Text(title).fontWeight(.medium).frame(width: 78, alignment: .leading)
            Text(domains).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(domains)
            Spacer(minLength: 0)
            Picker(title, selection: model.route(index)) {
                Text("直连").tag("direct")
                Text("SOCKS5").tag("local")
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 152)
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
        }.padding(22).frame(width: 420)
    }
}

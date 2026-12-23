import SwiftUI

struct LocalPowerButton: View {
    @ObservedObject var model: LocalProxyModel
    var compact = false

    var body: some View {
        let available = !model.applyingProxy && (model.running || model.canStart)
        let fill = model.running ? XDialPalette.danger : XDialPalette.primaryAction
        Button {
            if model.running { model.stop() } else { model.start() }
        } label: {
            HStack(spacing: 6) {
                if model.connecting { ProgressView().controlSize(.small) }
                else { Image(systemName: "power").accessibilityHidden(true) }
                Text(model.actionTitle)
            }
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .frame(maxWidth: compact ? nil : .infinity)
            .padding(.horizontal, 10).frame(height: compact ? 26 : 34)
            .foregroundStyle(available ? XDialPalette.surface : XDialPalette.disabled)
            .background(available ? fill : XDialPalette.divider, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available)
    }
}

struct LocalInspector: View {
    @ObservedObject var model: LocalProxyModel
    @Binding var adding: Bool
    var dismiss: (() -> Void)? = nil
    @State private var copied: String?
    @State private var reset: Task<Void, Never>?

    private var modes: [(AccessMode, String)] {
        if model.scenarios.isEmpty { return [(.ai, "AI 分流"), (.myIP, "MyIP 代理")] }
        return [(.automatic, "自动"), (.ai, "AI 分流"), (.myIP, "MyIP"), (.company, "公司网络")]
    }

    private var compact: Bool { model.mode == .automatic || (model.mode == .company && model.includeAI) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 8 : 13) {
                    HStack(spacing: 7) {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(XDialPalette.accent)
                        Text("网络控制").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        if model.locked {
                            Label("停止后可编辑", systemImage: "lock")
                                .foregroundStyle(XDialPalette.textSecondary).font(.caption)
                        }
                        if let dismiss {
                            LocalIconButton(symbol: "xmark", label: "关闭网络控制", action: dismiss)
                        }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("接管方式").fontWeight(.medium)
                        LocalSegments(title: "接管方式", selection: $model.useTUN,
                                      choices: [(false, model.linked || model.systemProxyActive ? "系统代理" : "本机代理"), (true, "TUN 模式")],
                                      prominent: true).disabled(model.locked)
                        if model.useTUN {
                            Label("TCP · UDP · DNS", systemImage: "network")
                                .foregroundStyle(XDialPalette.textSecondary).frame(height: 20)
                        } else {
                            HStack {
                                Text("系统代理联动")
                                Spacer()
                                Toggle("系统代理联动", isOn: Binding(get: { model.linked }, set: model.setProxyLink))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .disabled(model.applyingProxy || model.connecting || (!model.running && !model.linked))
                                    .help("仅联动已指向此地址的 HTTP、HTTPS 和 SOCKS 代理。关闭联动后可修改端口。")
                            }.frame(height: 20)
                        }
                    }
                    LocalDivider()
                    VStack(alignment: .leading, spacing: 7) {
                        Text("接入方式").fontWeight(.medium)
                        LocalSegments(title: "接入方式", selection: $model.mode, choices: modes,
                                      prominent: true).disabled(model.locked)
                        if model.mode == .automatic { automaticStatus }
                        if model.mode == .company {
                            Picker("公司场景", selection: $model.scenarioID) {
                                ForEach(model.scenarios) { choice in
                                    Text(choice.name + (choice.vpn ? " · VPN" : " · 无需 VPN")).tag(choice.id)
                                }
                            }.disabled(model.locked)
                            Toggle("同时启用 AI 分流", isOn: $model.includeAI).disabled(model.locked)
                        }
                    }
                    if model.needsUpstream { upstream }
                    LocalDivider()
                    localAddress
                }
                .font(.system(size: 12)).padding(.horizontal, 15).padding(.vertical, compact ? 10 : 15)
            }
            LocalDivider()
            VStack(alignment: .leading, spacing: 9) {
                Text(model.proxySummary)
                    .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                LocalPowerButton(model: model)
            }.padding(.horizontal, 13).padding(.vertical, compact ? 10 : 13)
        }
        .onDisappear { reset?.cancel() }
    }

    private var automaticStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: model.selection?.office == true ? "building.2" :
                    (model.selection?.network.wifiScenario == nil ? "globe.asia.australia" : "wifi"))
                    .foregroundStyle(XDialPalette.accent)
                Text(model.selection == nil ? "自动选场景" : model.currentScenario?.name ?? "自动选场景")
                    .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                LocalIconButton(symbol: "arrow.clockwise", label: "重新检测出口") { model.requestSurvey() }
            }
            if let choice = model.selection {
                Text(choice.reason).foregroundStyle(XDialPalette.textSecondary)
            }
            if !model.surveyStatus.isEmpty {
                Text(model.surveyStatus).foregroundStyle(XDialPalette.warning)
            }
            if model.pendingLogin != nil {
                Button("登录公司 VPN") { model.showVPNLogin = true }.buttonStyle(.link)
            }
            if model.hasWiFiRules && (model.wifiAccess == .permissionRequired || model.wifiAccess == .denied) {
                Button {
                    model.requestWiFiAccess()
                } label: {
                    Label("开启 Wi-Fi 自动识别", systemImage: "wifi")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(XDialPalette.accent)
                }.buttonStyle(.plain).accessibilityLabel("开启 Wi-Fi 自动识别")
                Text("macOS 需要位置权限才能读取 Wi-Fi 名称。").font(.caption)
                    .foregroundStyle(XDialPalette.textSecondary)
            } else if model.hasWiFiRules && model.wifiAccess == .unavailable {
                Text("Wi-Fi 名称不可用，按出口地区选择").font(.caption)
            } else if let key = model.editableOfficeKey {
                let saved = model.isOfficeKey(key)
                Button {
                    model.setOfficeWiFi(key, enabled: !saved)
                } label: {
                    Text(saved ? "取消当前 Wi-Fi 的公司标记" : "将当前 Wi-Fi 设为公司网络")
                        .foregroundStyle(XDialPalette.accent)
                }.buttonStyle(.plain).disabled(model.connecting)
                    .help("仅在本机记住此 Wi-Fi，之后自动切换公司场景。")
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 9).padding(.top, 3)
        .background(XDialPalette.elevated, in: RoundedRectangle(cornerRadius: 7))
    }

    private var upstream: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("MyIP 线路").fontWeight(.medium)
                Spacer()
                Menu("选择线路") {
                    if model.nodes.count > 1 {
                        ForEach(model.nodes) { node in
                            Button {
                                if !model.select(node) { model.message = "线路不可用。" }
                            } label: {
                                if model.selectedID == node.id { Label(node.name, systemImage: "checkmark") }
                                else { Text(node.name) }
                            }
                        }
                        Divider()
                    }
                    Button("重新读取 v2rayN") { model.readV2Ray() }
                    Button("从文件导入…") { model.chooseFile() }
                    Button("手动添加 SOCKS5…") { adding = true }
                }.menuStyle(.borderlessButton).fixedSize().disabled(model.locked)
            }
            HStack(spacing: 9) {
                Image(systemName: "network").font(.system(size: 16))
                    .foregroundStyle(XDialPalette.accent).frame(width: 32, height: 32)
                    .background(XDialPalette.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    if let line = model.upstream {
                        let host = "\(line.socksServer):\(String(line.socksPort))"
                        Text(host).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled).help(host)
                        Text("SOCKS5  ·  \(model.source)").font(.caption).foregroundStyle(XDialPalette.textSecondary)
                    } else {
                        Text("未选择上游线路")
                    }
                }
                Spacer(minLength: 0)
            }.padding(9).background(XDialPalette.elevated, in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private var localAddress: some View {
        VStack(spacing: 9) {
            HStack(spacing: 0) {
                Text("本机地址").fontWeight(.medium)
                Spacer()
                if model.locked || model.linked {
                    Text(model.address).monospacedDigit().textSelection(.enabled)
                } else {
                    Text("127.0.0.1:").monospacedDigit()
                    TextField("端口", text: $model.portText).frame(width: 58)
                }
            }
            HStack(spacing: 8) {
                copyButton("HTTP", scheme: "http")
                copyButton("SOCKS5h", scheme: "socks5h")
            }
        }
    }

    private func copyButton(_ name: String, scheme: String) -> some View {
        Button {
            model.copyAddress(scheme)
            copied = scheme
            reset?.cancel()
            reset = Task {
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                copied = nil
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied == scheme ? "checkmark" : "doc.on.doc")
                Text(copied == scheme ? "已复制" : name)
            }.frame(maxWidth: .infinity).frame(height: 27)
                .foregroundStyle(XDialPalette.accent)
                .background(XDialPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("复制 \(name)").help("复制 \(scheme)://\(model.address)")
    }
}

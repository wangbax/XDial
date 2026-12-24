import SwiftUI

struct LocalPowerButton: View {
    @ObservedObject var model: LocalProxyModel
    var compact = false

    var body: some View {
        let available = model.canToggle
        let fill = model.running ? XDialPalette.danger.opacity(0.1) : XDialPalette.primaryAction
        let ink = model.running ? XDialPalette.danger : XDialPalette.surface
        Button {
            if model.running { model.stop() } else { model.start() }
        } label: {
            HStack(spacing: 6) {
                if model.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "power").accessibilityHidden(true) }
                Text(model.actionTitle)
            }
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .frame(maxWidth: compact ? nil : .infinity)
            .padding(.horizontal, 14).frame(height: compact ? 31 : 36)
            .foregroundStyle(available ? ink : XDialPalette.disabled)
            .background(available ? fill : XDialPalette.divider, in: Capsule())
            .contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle()).disabled(!available)
            .interactionMotion(LocalMotion.release, value: model.actionTitle)
    }
}

struct LocalInspector: View {
    @ObservedObject var model: LocalProxyModel
    let configure: (ConfigurationTab) -> Void
    let dismiss: () -> Void
    @State private var copied: String?
    @State private var reset: Task<Void, Never>?

    private var modes: [(AccessMode, String)] {
        if model.scenarios.isEmpty { return [(.ai, "AI 分流"), (.globalProxy, "全局代理")] }
        return [(.automatic, "自动"), (.ai, "AI 分流"), (.globalProxy, "全局"), (.company, "公司网络")]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("网络控制").font(.system(size: 17, weight: .bold))
                if model.locked {
                    DashboardBadge(title: "停止后可编辑", symbol: "lock", color: XDialPalette.textSecondary)
                }
                Spacer()
                LocalIconButton(symbol: "xmark", label: "关闭网络控制", action: dismiss)
            }.padding(.horizontal, 20).frame(height: 52)
            if let message = model.message {
                HStack {
                    Text(message).foregroundStyle(XDialPalette.warning).font(.callout)
                        .textSelection(.enabled).lineLimit(3).help(message)
                    Spacer()
                    LocalIconButton(symbol: "xmark", label: "关闭提示") { model.message = nil }
                }.padding(.horizontal, 18).padding(.bottom, 9)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    panel("接管方式", symbol: "desktopcomputer") {
                        LocalSegments(title: "接管方式", selection: $model.useTUN,
                                      choices: [(false, model.linked || model.systemProxyActive ? "系统代理" : "本机代理"),
                                                (true, "TUN 模式")], prominent: true).disabled(model.locked)
                        if model.useTUN {
                            Label("TCP · UDP · DNS", systemImage: "network")
                                .foregroundStyle(XDialPalette.textSecondary).frame(height: 20)
                        } else {
                            HStack {
                                Text("系统代理联动")
                                Spacer()
                                Toggle("系统代理联动", isOn: Binding(get: { model.linked }, set: model.setProxyLink))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .disabled(model.busy || (!model.running && !model.linked))
                                    .help("仅联动已指向此地址的 HTTP、HTTPS 和 SOCKS 代理。关闭联动后可修改端口。")
                            }.frame(height: 20)
                        }
                    }
                    panel("接入方式", symbol: "arrow.triangle.branch") {
                        LocalSegments(title: "接入方式", selection: $model.mode, choices: modes,
                                      prominent: true).disabled(model.locked)
                        if model.mode == .automatic { automaticStatus }
                        if model.mode == .company {
                            Picker("公司场景", selection: Binding(get: { model.scenarioID }, set: model.chooseScenario)) {
                                ForEach(model.scenarios) { choice in
                                    Text(choice.name + (choice.vpn ? " · VPN" : " · 无需 VPN")).tag(choice.id)
                                }
                            }.disabled(model.locked)
                            Toggle("同时启用 AI 分流", isOn: Binding(get: { model.includeAI }, set: { enabled in
                                model.includeAI = enabled
                                UserDefaults.standard.set(enabled, forKey: "companyIncludeAI")
                            })).toggleStyle(.switch).controlSize(.small).disabled(model.locked || model.nodes.isEmpty)
                        }
                    }
                    if model.needsUpstream { upstream.transition(.opacity.combined(with: .offset(y: -6))) }
                    HStack {
                        Button("管理线路") { configure(.lines) }.buttonStyle(LocalActionStyle())
                        Button("配置场景") { configure(.scenes) }.buttonStyle(LocalActionStyle())
                        Spacer()
                    }.padding(.horizontal, 4)
                    localAddress
                }
                .font(.system(size: 12)).padding(.horizontal, 13).padding(.bottom, 12)
                .interactionMotion(LocalMotion.disclosure, value: model.mode)
                .interactionMotion(LocalMotion.release, value: model.useTUN)
                .interactionMotion(LocalMotion.disclosure, value: model.needsUpstream)
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(model.statusColor).frame(width: 7, height: 7)
                    Text(model.proxySummary)
                        .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LocalPowerButton(model: model)
            }.padding(.horizontal, 17).padding(.vertical, 13)
             .background(XDialPalette.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .interactionMotion(LocalMotion.release, value: model.message != nil)
        .onDisappear { reset?.cancel() }
    }

    private func panel<Content: View>(_ title: String, symbol: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            panelTitle(title, symbol: symbol)
            content()
        }.padding(14).dashboardCard()
    }

    private func panelTitle(_ text: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(XDialPalette.accent)
            Text(text)
        }.font(.system(size: 13, weight: .semibold))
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
                }.buttonStyle(LocalPressStyle()).accessibilityLabel("开启 Wi-Fi 自动识别")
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
                }.buttonStyle(LocalPressStyle()).disabled(model.busy)
                    .help("仅在本机记住此 Wi-Fi，之后自动切换公司场景。")
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 9).padding(.top, 3)
        .background(XDialPalette.elevated, in: RoundedRectangle(cornerRadius: 11))
    }

    private var upstream: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                panelTitle("代理线路", symbol: "network")
                Spacer()
                Menu("选择线路") {
                    if !model.nodes.isEmpty {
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
                    Button("管理代理线路…") { configure(.lines) }
                    Button("从文件导入…") { model.chooseFile() }
                }.menuStyle(.borderlessButton).fixedSize().disabled(model.locked)
            }
            HStack(spacing: 9) {
                DashboardIcon(symbol: "globe", size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    if let line = model.upstream {
                        let host = "\(line.socksServer):\(String(line.socksPort))"
                        Text(line.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(line.name)
                        Text("SOCKS5  ·  \(host)").font(.caption).foregroundStyle(XDialPalette.textSecondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(host)
                    } else {
                        Text("未选择上游线路")
                    }
                }
                Spacer(minLength: 0)
            }.padding(9).background(XDialPalette.elevated, in: RoundedRectangle(cornerRadius: 11))
        }.padding(14).dashboardCard()
    }

    private var localAddress: some View {
        VStack(spacing: 9) {
            HStack(spacing: 0) {
                panelTitle("本机地址", symbol: "link")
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
        }.padding(14).dashboardCard()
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
                Image(systemName: copied == scheme ? "checkmark" : "doc.on.doc").contentTransition(.opacity)
                Text(copied == scheme ? "已复制" : name).contentTransition(.opacity)
            }.interactionMotion(LocalMotion.release, value: copied == scheme)
                .frame(maxWidth: .infinity).frame(height: 29)
                .foregroundStyle(XDialPalette.accent)
                .background(XDialPalette.accent.opacity(0.08), in: Capsule())
                .contentShape(Rectangle())
        }.buttonStyle(LocalPressStyle()).accessibilityLabel("复制 \(name)").help("复制 \(scheme)://\(model.address)")
    }
}

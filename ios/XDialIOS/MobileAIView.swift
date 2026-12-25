import SwiftUI
import Libbox

struct MobileAIView: View {
    @EnvironmentObject private var app: AppState
    @State private var sceneID: String
    @State private var services: [MobileAIService] = []
    @State private var saveFailed = false

    init(scenarioID: String) {
        _sceneID = State(initialValue: scenarioID)
    }

    private var scene: Scenario? { app.profile.scenarios.first { $0.id == sceneID } }
    private var lines: [Line] { app.profile.lines.filter { app.isUsableDefaultRouteLine($0) } }

    var body: some View {
        Form {
            Section {
                if !app.profile.scenarios.isEmpty {
                    Picker(app.tr("编辑场景", "Edit scenario"), selection: $sceneID) {
                        ForEach(app.profile.scenarios) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("ai-scene")
                } else {
                    Button(app.tr("新建直连场景", "Create a direct scenario")) {
                        app.createScenario(from: .blank, named: app.tr("AI 分流", "AI routing"))
                        sceneID = app.profile.activeScenarioID
                    }
                    .disabled(!app.canMutateConfiguration)
                }
                NavigationLink {
                    MobileRegionView()
                } label: {
                    Label(app.tr("地区与自动场景", "Regions & automatic scenarios"), systemImage: "globe.asia.australia")
                }
                NavigationLink {
                    ConfigurationView()
                } label: {
                    Label(app.tr("线路与规则", "Lines & Rules"), systemImage: "point.3.connected.trianglepath.dotted")
                }
                NavigationLink {
                    MobileLatencyView()
                } label: {
                    Label(app.tr("AI 测速", "AI latency"), systemImage: "speedometer")
                }
                .accessibilityIdentifier("ai-latency")
                NavigationLink {
                    MobileConnectionView()
                } label: {
                    Label(app.tr("实时连接日志", "Live connections"), systemImage: "list.bullet.rectangle")
                }
            } footer: {
                Text(app.canMutateConfiguration
                     ? app.tr("选择场景只会切换编辑对象。修改后会保存为优先匹配的普通规则。", "Editing a scenario does not activate it. Changes are saved as high-priority rules.")
                     : app.tr("当前为只读预览，断开后可修改。", "Read-only preview. Disconnect to edit."))
            }

            if let scene {
                Section {
                    LabeledContent(app.tr("默认出口", "Default route"), value: name(scene.defaultTargetID))
                    if !services.isEmpty {
                        let proxies = lines.filter { $0.type == "socks" }
                        Menu {
                            ForEach(proxies) { line in
                                Button(line.name) { assign(services.filter(\.recommended), to: line.id) }
                            }
                        } label: {
                            Label(app.tr("为 Gemini 和 Claude 选择线路", "Route Gemini and Claude together"),
                                  systemImage: "arrow.triangle.branch")
                        }
                        .disabled(!app.canMutateConfiguration || proxies.isEmpty)
                        .accessibilityIdentifier("ai-both")
                        if proxies.isEmpty {
                            Text(app.tr("请先在线路中添加并启用 SOCKS5。", "Add and enable a SOCKS5 line first."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text(app.tr("仅修改所选场景，保留 OpenAI 与其他流量的原有规则。", "Only this scenario changes. OpenAI and other traffic keep their original routes."))
                }

                if services.isEmpty {
                    Text(app.tr("暂时无法预览，请检查该场景是否引用了已删除的规则。", "Preview unavailable. Check for missing rules."))
                }
                ForEach(services) { service in
                    Section {
                        HStack {
                            Text(service.name).font(.headline)
                            Spacer()
                            Menu {
                                ForEach(lines) { line in
                                    Button { assign([service], to: line.id) } label: {
                                        Label(line.name, systemImage: lineSymbol(line.type))
                                    }
                                }
                                if scene.bindings.contains(where: { binding in
                                    app.profile.ruleSets.contains { $0.id == binding.ruleSetID && service.matches($0) }
                                }) {
                                    Divider()
                                    Button(app.tr("移除优先规则", "Remove override")) { assign([service], to: nil) }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(summary(service))
                                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                                }
                                .font(.subheadline.weight(.medium))
                            }
                            .disabled(!app.canMutateConfiguration)
                            .accessibilityIdentifier("ai-route-" + service.name)
                        }
                        ForEach(service.routes) { route in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(route.domain).font(.subheadline).textSelection(.enabled)
                                Label(route.targets.map(name).joined(separator: " / "),
                                      systemImage: "arrow.turn.down.right")
                                    .font(.caption.weight(.medium)).foregroundStyle(XDialTheme.accent)
                            }
                        }
                    }
                }
                Section {
                    Text(app.tr("这是配置预览。涉及远程规则、IP 或应用条件时会列出可能的出口，实际结果由隧道决定。",
                                "This is a preview. Remote, IP and app rules may require runtime information. Possible routes are listed together."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .xdialGroupedBackground()
        .navigationTitle(app.tr("AI 分流", "AI routing"))
        .onAppear { reload() }
        .onChange(of: sceneID) { reload() }
        .onChange(of: app.profile) { reload() }
        .alert(app.tr("保存失败", "Save failed"), isPresented: $saveFailed) { Button("OK") {} }
    }

    private func reload() {
        if scene == nil { sceneID = app.profile.activeScenarioID }
        services = scene.map { MobileAIService.preview(app.profile, scenario: $0) } ?? []
    }

    private func name(_ target: String) -> String {
        app.profile.mobileTargetName(target, chinese: app.language == .zh)
    }

    private func summary(_ service: MobileAIService) -> String {
        let ids = Set(service.routes.flatMap(\.targets))
        if ids.count == 1, let first = ids.first { return name(first) }
        return app.tr("\(ids.count) 个出口", "\(ids.count) routes")
    }

    private func assign(_ services: [MobileAIService], to id: String?) {
        guard app.canMutateConfiguration, scene != nil,
              id == nil || lines.contains(where: { $0.id == id }) else { return }
        var edited = app.profile
        for service in services { service.apply(lineID: id, to: sceneID, in: &edited) }
        app.profile = edited
        saveFailed = !app.save()
    }
}

struct MobileRegionView: View {
    @EnvironmentObject private var app: AppState
    @State private var regions: [String: String] = [:]
    @State private var newCode = ""
    private let standard = ["CN", "HK", "MO", "SG", "*"]
    private var keys: [String] {
        standard + regions.keys.filter { !standard.contains($0) }.sorted()
    }
    private var code: String { newCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    var body: some View {
        Form {
            Section {
                ForEach(keys, id: \.self) { key in
                    Picker(regionName(key), selection: Binding(
                        get: { regions[key] ?? "" },
                        set: { target in
                            guard app.canMutateConfiguration else { return }
                            regions[key] = target.isEmpty ? nil : target
                            persist()
                        }
                    )) {
                        Text(key == "*" ? app.tr("保持选择", "Keep selection") : app.tr("使用其他地区设置", "Use fallback")).tag("")
                        ForEach(app.profile.scenarios) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("region-" + key)
                }
            } footer: {
                Text(app.tr("自动选择依次匹配地点、Wi-Fi、出口地区。可将公司 Wi-Fi 登记在公司场景，将新加坡指向海外场景。仅保存在此设备。",
                            "Auto matches places, Wi-Fi and then the exit region. Assign office Wi-Fi to its own scenario and Singapore to Overseas. Saved on this device."))
            }
            Section {
                HStack {
                    TextField(app.tr("两位地区代码", "Two-letter region code"), text: $newCode)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    Menu(app.tr("添加", "Add")) {
                        ForEach(app.profile.scenarios) { scene in
                            Button(scene.name) {
                                guard app.canMutateConfiguration else { return }
                                regions[code] = scene.id
                                newCode = ""
                                persist()
                            }
                        }
                    }
                    .disabled(keys.contains(code) || code.count != 2 || !Locale.Region.isoRegions.contains(Locale.Region(code)))
                }
                Button(app.tr("恢复预置地区设置", "Restore preset regions")) {
                    UserDefaults.standard.removeObject(forKey: MobileRegionMap.storageKey)
                    regions = MobileRegionMap.effective(for: app.profile)
                    app.updateScenarioAutoPolicy()
                }
            }
        }
        .disabled(!app.canMutateConfiguration)
        .xdialGroupedBackground()
        .navigationTitle(app.tr("地区与自动场景", "Regions & scenarios"))
        .onAppear { regions = MobileRegionMap.effective(for: app.profile) }
    }

    private func regionName(_ key: String) -> String {
        if key == "*" { return app.tr("其他地区", "Other regions") }
        return Locale(identifier: app.language == .zh ? "zh-Hans" : "en").localizedString(forRegionCode: key) ?? key
    }

    private func persist() {
        MobileRegionMap.save(regions, for: app.profile)
        app.updateScenarioAutoPolicy()
    }
}

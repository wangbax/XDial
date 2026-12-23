import SwiftUI

struct RouteGroup: Identifiable {
    let name: String
    let index: Int?
    let domains: [String]
    let outbound: String
    var id: String { name }
    var label: String {
        switch outbound {
        case "local": "MyIP"
        case "preset": "按场景"
        default: "直连"
        }
    }

    var badgeColor: Color { outbound == "local" ? XDialPalette.accent : XDialPalette.textSecondary }

    var icon: (String, Color) {
        switch name {
        case "OpenAI": ("atom", XDialPalette.accent)
        case "Gemini": ("sparkle", XDialPalette.download)
        case "Claude": ("sun.max.fill", XDialPalette.duration)
        default: ("globe", XDialPalette.textSecondary)
        }
    }
}

struct LocalRoutes: View {
    @ObservedObject var model: LocalProxyModel
    let query: String
    @State private var expanded: Set<String> = ["OpenAI", "Gemini"]
    @State private var hovered: String?

    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func groups(for model: LocalProxyModel) -> [RouteGroup] {
        let automatic = model.mode == .automatic
        guard model.usesAI || automatic, let scene = model.scene else { return [] }
        var result: [RouteGroup] = []
        for i in scene.bindings.indices {
            guard let rule = model.profile.ruleSets.first(where: { $0.id == scene.bindings[i].ruleSetID }) else { continue }
            let override = model.selection?.usesMyIP == true && ["Gemini", "Claude"].contains(rule.name)
            result.append(RouteGroup(name: rule.name, index: i, domains: rule.domains,
                                     outbound: automatic ? (override ? "local" : "preset") : scene.bindings[i].lineID))
        }
        if model.mode == .ai || automatic {
            result.append(RouteGroup(name: "其他请求", index: nil, domains: [],
                                     outbound: automatic ? "preset" : scene.defaultLineID))
        }
        return result
    }

    private func matching(_ group: RouteGroup) -> RouteGroup? {
        let label = group.label
        if filter.isEmpty || group.name.localizedCaseInsensitiveContains(filter)
            || label.localizedCaseInsensitiveContains(filter) { return group }
        let matches = group.domains.filter { $0.localizedCaseInsensitiveContains(filter) }
        guard !matches.isEmpty else { return nil }
        return RouteGroup(name: group.name, index: group.index, domains: matches, outbound: group.outbound)
    }

    var body: some View {
        let rows = Self.groups(for: model).compactMap(matching)
        VStack(spacing: 0) {
            if model.mode == .automatic {
                automaticHeader
            } else if model.mode == .company, model.includeAI, let scenario = model.currentScenario {
                HStack(spacing: 10) {
                    Image(systemName: "building.2").foregroundStyle(XDialPalette.accent)
                    Text(scenario.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text("\(scenario.rules) 组场景规则").foregroundStyle(XDialPalette.textSecondary)
                    Spacer()
                    Text(scenario.vpn ? "公司 VPN" : "无需 VPN")
                }.font(.callout).padding(14).background(XDialPalette.elevated)
                LocalDivider()
            }
            if model.mode == .automatic && model.selection == nil {
                ContentUnavailableView("自动选场景", systemImage: "globe.asia.australia",
                                       description: Text(model.surveyStatus))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.mode == .automatic && model.scene == nil && !model.needsUpstream {
                ContentUnavailableView("使用原版场景规则", systemImage: "checkmark.circle",
                                       description: Text("此地区无需额外的 MyIP 线路。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.mode == .myIP && !model.nodes.isEmpty {
                let lines = model.nodes.filter {
                    filter.isEmpty || "\($0.name) \($0.socksServer):\($0.socksPort)".localizedCaseInsensitiveContains(filter)
                }
                choices("MyIP 线路", "进入 XDial 的所有请求都使用选中的 SOCKS5 线路。", choices: lines) { line in
                    choiceRow(icon: "network", name: line.name,
                              detail: "\(line.socksServer):\(String(line.socksPort))", selected: model.selectedID == line.id) {
                        if !model.select(line) { model.message = "线路不可用。" }
                    }
                }
            } else if !model.usesAI && model.mode == .company {
                let scenarios = model.scenarios.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
                choices("公司场景", "流量按场景规则分流。开启「同时启用 AI 分流」可单独指定 AI 服务的出口。", choices: scenarios) { scenario in
                    choiceRow(icon: scenario.vpn ? "lock.shield" : "building.2", name: scenario.name,
                              detail: "\(scenario.rules) 组规则  ·  \(scenario.vpn ? "公司 VPN" : "无需 VPN")",
                              selected: model.scenarioID == scenario.id) {
                        model.scenarioID = scenario.id
                    }
                }
            } else if model.scene == nil {
                ContentUnavailableView("请选择 MyIP 线路", systemImage: "network",
                                       description: Text("从网络控制中导入线路，或手动添加 SOCKS5。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                tableHeader(rows)
                if rows.isEmpty {
                    ContentUnavailableView("没有匹配的规则", systemImage: "magnifyingglass",
                                           description: Text("请尝试其他服务名、域名或出口。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { group in
                                groupRow(group)
                                if expanded.contains(group.id) || !filter.isEmpty {
                                    ForEach(group.domains, id: \.self) { domain in
                                        domainRow(domain, group)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var automaticHeader: some View {
        if let selection = model.selection, let scenario = model.currentScenario {
            HStack(spacing: 11) {
                Image(systemName: selection.office ? "building.2" : "arrow.triangle.branch").font(.system(size: 16))
                    .foregroundStyle(XDialPalette.accent).frame(width: 32, height: 32)
                    .background(XDialPalette.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(scenario.name).fontWeight(.semibold).lineLimit(1)
                        Text(scenario.vpn ? "公司 VPN" : "无需 VPN").font(.caption)
                            .foregroundStyle(XDialPalette.textSecondary)
                    }
                    Text(selection.usesMyIP ? "Gemini 和 Claude 走 MyIP，其他请求按场景分流。" :
                            "当前请求均按场景分流。公司 Wi-Fi 或中国大陆、港澳出口下，Gemini 和 Claude 走 MyIP。")
                        .font(.callout).foregroundStyle(XDialPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).padding(.vertical, 10).background(XDialPalette.elevated)
            LocalDivider()
        }
    }

    private func choices<Item: Identifiable, Row: View>(_ title: String, _ explanation: String,
        choices: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).fontWeight(.semibold)
                Text("·  \(choices.count)").foregroundStyle(XDialPalette.textSecondary)
                Spacer()
            }.padding(14)
            LocalDivider()
            if choices.isEmpty {
                ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(choices, content: row) }
                }
            }
            LocalDivider()
            Text(explanation).font(.callout).foregroundStyle(XDialPalette.textSecondary).padding(14)
        }
    }

    private func choiceRow(icon: String, name: String, detail: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 26, height: 26)
                    .background(XDialPalette.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                Text(name).fontWeight(.medium).foregroundStyle(XDialPalette.textPrimary)
                Spacer()
                Text(detail).font(.callout).foregroundStyle(XDialPalette.textSecondary)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            }
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(selected ? XDialPalette.selection : XDialPalette.textSecondary)
            .padding(.horizontal, 14).frame(height: 46)
            .background(selected ? XDialPalette.selection.opacity(0.1) : XDialPalette.surface)
            .overlay(alignment: .bottom) { LocalDivider() }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.locked)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tableHeader(_ rows: [RouteGroup]) -> some View {
        let ids = Set(rows.filter { !$0.domains.isEmpty }.map(\.id))
        let domainCount = rows.reduce(0) { $0 + $1.domains.count }
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(rows.count) 组规则").fontWeight(.semibold)
                Text("·").foregroundStyle(XDialPalette.disabled)
                Text("\(domainCount) 个域名").foregroundStyle(XDialPalette.textSecondary)
                Spacer()
                if !ids.isEmpty && filter.isEmpty {
                    let all = ids.isSubset(of: expanded)
                    Button {
                        if all { expanded.removeAll() } else { expanded = ids }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: all ? "chevron.up.chevron.down" : "chevron.down.2")
                            Text(all ? "全部折叠" : "全部展开")
                        }.font(.system(size: 12)).foregroundStyle(XDialPalette.accent)
                    }.buttonStyle(.plain)
                }
            }.frame(height: 36).padding(.horizontal, 14)
            HStack(spacing: 0) {
                Text("服务与域名")
                Spacer()
                Text("匹配方式").frame(width: 116, alignment: .leading)
                Text("出口线路").frame(width: 135, alignment: .center)
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            .padding(.leading, 14).padding(.trailing, 12).frame(height: 27)
            LocalDivider()
        }
    }

    private func groupRow(_ group: RouteGroup) -> some View {
        let open = !filter.isEmpty || expanded.contains(group.id)
        let isDefault = group.index == nil
        return HStack(spacing: 0) {
            Button {
                if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 11)
                        .foregroundStyle(XDialPalette.textSecondary).opacity(isDefault || !filter.isEmpty ? 0 : 1)
                    Image(systemName: group.icon.0).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(group.icon.1).frame(width: 23, height: 23)
                        .background(group.icon.1.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
                    Text(group.name).fontWeight(.semibold)
                    if !isDefault {
                        Text("\(group.domains.count)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(XDialPalette.textSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(XDialPalette.divider.opacity(0.6), in: Capsule())
                    }
                    Spacer()
                    Text(isDefault ? "默认规则" : "域名后缀")
                        .font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                        .frame(width: 116, alignment: .leading)
                }.frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain).allowsHitTesting(!isDefault && filter.isEmpty)
            .accessibilityLabel(isDefault ? group.name : (open ? "折叠 " : "展开 ") + group.name)
            if model.locked || model.mode == .automatic {
                let proxy = group.outbound == "local"
                let color = group.badgeColor
                HStack(spacing: 4) {
                    Image(systemName: proxy ? "network" : group.outbound == "preset" ? "arrow.triangle.branch" : "arrow.up.right")
                    Text(group.label)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color).frame(width: 70, height: 22)
                .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .frame(width: 135)
            } else {
                LocalSegments(title: group.name, selection: model.route(group.index),
                              choices: [("direct", "直连"), ("local", "MyIP")])
                    .frame(width: 135)
            }
        }
        .padding(.horizontal, 12)
        .background(XDialPalette.elevated)
        .overlay(alignment: .bottom) { LocalDivider() }
    }

    private func domainRow(_ domain: String, _ group: RouteGroup) -> some View {
        let hover = domain == hovered
        return HStack(spacing: 0) {
            Image(systemName: "globe").foregroundStyle(XDialPalette.disabled).frame(width: 22)
            Text(domain).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(domain)
            Spacer(minLength: 5)
            if hover {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(domain, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").frame(width: 26, height: 24)
                }.buttonStyle(.plain).help("复制域名").accessibilityLabel("复制 \(domain)")
                .foregroundStyle(XDialPalette.accent).padding(.trailing, 8)
            }
            Text("域名后缀").frame(width: 116, alignment: .leading)
                .foregroundStyle(XDialPalette.textSecondary)
            Text(group.label).frame(width: 135)
                .foregroundStyle(XDialPalette.textSecondary)
        }
        .font(.system(size: 12))
        .padding(.leading, 39).padding(.trailing, 12).frame(height: 26)
        .background(hover ? XDialPalette.selection.opacity(0.1) : XDialPalette.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(XDialPalette.divider.opacity(0.48)).frame(height: 1) }
        .overlay(alignment: .leading) {
            if hover { Rectangle().fill(XDialPalette.selection).frame(width: 3) }
        }
        .onHover { inside in
            if inside { hovered = domain } else if hover { hovered = nil }
        }
        .contextMenu {
            Button("复制域名") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(domain, forType: .string)
            }
        }
    }
}

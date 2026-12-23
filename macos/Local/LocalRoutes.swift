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

    var icon: (String, Color) { Self.icon(for: name) }

    static func icon(for name: String) -> (String, Color) {
        switch name {
        case "OpenAI": ("atom", XDialPalette.accent)
        case "ChatGPT": ("bubble.left.and.bubble.right.fill", XDialPalette.accent)
        case "Gemini": ("sparkle", XDialPalette.download)
        case "Claude": ("sun.max.fill", XDialPalette.duration)
        default: ("globe", XDialPalette.textSecondary)
        }
    }
}

struct LocalRoutes: View {
    @ObservedObject var model: LocalProxyModel
    let query: String
    let showControls: () -> Void
    @State private var expanded = Set<String>()
    @State private var initialExpansion = true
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
        VStack(spacing: 12) {
            contextCard
            if model.mode == .automatic && model.selection == nil {
                DashboardEmpty(symbol: "globe.asia.australia", title: "自动选场景", detail: model.surveyStatus)
                    .dashboardCard()
            } else if model.mode == .automatic && model.scene == nil && !model.needsUpstream {
                DashboardEmpty(symbol: "checkmark.circle", title: "使用原版场景规则", detail: "此地区无需额外的 MyIP 线路。")
                    .dashboardCard()
            } else if model.mode == .myIP && !model.nodes.isEmpty {
                let lines = model.nodes.filter {
                    filter.isEmpty || "\($0.name) \($0.socksServer):\($0.socksPort)".localizedCaseInsensitiveContains(filter)
                }
                choices("MyIP 线路", items: lines) { line in
                    choiceRow(icon: "network", name: line.name,
                              detail: "\(line.socksServer):\(String(line.socksPort))", selected: model.selectedID == line.id) {
                        if !model.select(line) { model.message = "线路不可用。" }
                    }
                }
            } else if !model.usesAI && model.mode == .company {
                let scenes = model.scenarios.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
                choices("公司场景", items: scenes) { scene in
                    choiceRow(icon: scene.vpn ? "lock.shield" : "building.2", name: scene.name,
                              detail: "\(scene.rules) 组规则  ·  \(scene.vpn ? "公司 VPN" : "无需 VPN")",
                              selected: model.scenarioID == scene.id) {
                        model.scenarioID = scene.id
                    }
                }
            } else if model.scene == nil {
                DashboardEmpty(symbol: "network", title: "请选择 MyIP 线路", detail: "从网络控制中导入线路，或手动添加 SOCKS5。")
                    .dashboardCard()
            } else {
                let rows = Self.groups(for: model).compactMap(matching)
                if rows.isEmpty {
                    DashboardEmpty(symbol: "magnifyingglass", title: "没有匹配的规则", detail: "试试其他服务名、域名或出口。")
                        .dashboardCard()
                } else {
                    heading(rows)
                    GeometryReader { bounds in
                        ScrollView {
                            VStack(spacing: 10) {
                                ForEach(rows) { group in groupCard(group) }
                            }.padding(.bottom, 6)
                        }.onAppear {
                            guard initialExpansion, filter.isEmpty else { return }
                            initialExpansion = false
                            if bounds.size.height >= 390 { expanded.insert("OpenAI") }
                        }
                    }
                }
            }
        }
    }

    private var summary: String {
        switch model.mode {
        case .automatic:
            guard let choice = model.selection else { return "根据 Wi-Fi 和直连出口自动选择场景" }
            return choice.usesMyIP ? "Gemini 和 Claude 走 MyIP，其他请求按场景分流。" : "所有请求沿用当前场景的规则。"
        case .ai:
            return "按服务选择直连或 MyIP，未命中的请求使用默认规则。"
        case .company:
            return model.includeAI ? "AI 服务优先使用自选出口，其他请求按公司场景分流。" : "使用所选场景的规则。可在网络控制中开启 AI 分流。"
        case .myIP:
            return "所有进入 XDial 的请求都使用选中的 SOCKS5 线路。"
        }
    }

    private var contextCard: some View {
        let scene = model.mode == .company || (model.mode == .automatic && model.selection != nil)
            ? model.currentScenario : nil
        return HStack(spacing: 14) {
            DashboardIcon(symbol: model.selection?.office == true ? "building.2" : "arrow.triangle.branch", size: 44)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Text(scene?.name ?? model.mode.rawValue).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    if let scene {
                        DashboardBadge(title: scene.vpn ? "公司 VPN" : "无需 VPN", color: XDialPalette.textSecondary)
                    }
                    if model.mode == .automatic { DashboardBadge(title: "自动匹配", symbol: "wand.and.stars") }
                }
                Text(summary).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button(action: showControls) {
                Label("网络控制", systemImage: "slider.horizontal.3")
            }.buttonStyle(LocalActionStyle())
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(alignment: .trailing) {
            if model.mode == .automatic {
                LocalRegionMap(region: "").equatable().frame(width: 260).padding(.trailing, 36).opacity(0.66)
            }
        }.dashboardCard()
    }

    private func choices<Item: Identifiable, Row: View>(_ title: String, items: [Item],
                                                        @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(title)  ·  \(items.count)").font(.system(size: 13, weight: .semibold)).padding(.leading, 4)
            if items.isEmpty {
                DashboardEmpty(symbol: "magnifyingglass", title: "没有匹配项").dashboardCard()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 12)], spacing: 12) {
                        ForEach(items, content: row)
                    }
                }
            }
        }
    }

    private func choiceRow(icon: String, name: String, detail: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: icon, color: selected ? XDialPalette.accent : XDialPalette.textSecondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(.system(size: 14, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary).help(detail)
                }.lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(selected ? XDialPalette.selection : XDialPalette.divider)
            }
            .padding(18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.locked).dashboardCard()
        .overlay { if selected { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(XDialPalette.selection) } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func heading(_ rows: [RouteGroup]) -> some View {
        let ids = Set(rows.filter { !$0.domains.isEmpty }.map(\.id))
        let count = rows.reduce(0) { $0 + $1.domains.count }
        return HStack(spacing: 8) {
            Text("\(rows.count) 组规则").font(.system(size: 13, weight: .semibold))
            Text("·  \(count) 个域名").foregroundStyle(XDialPalette.textSecondary)
            Spacer()
            if !ids.isEmpty && filter.isEmpty {
                let all = ids.isSubset(of: expanded)
                Button {
                    if all { expanded.removeAll() } else { expanded = ids }
                } label: {
                    Label(all ? "全部折叠" : "全部展开", systemImage: all ? "chevron.up" : "chevron.down")
                        .foregroundStyle(XDialPalette.accent)
                }.buttonStyle(.plain)
            }
        }.font(.system(size: 12, weight: .medium)).frame(height: 21).padding(.horizontal, 6)
    }

    private func toggle(_ id: String) {
        if !expanded.insert(id).inserted { expanded.remove(id) }
    }

    private func groupCard(_ group: RouteGroup) -> some View {
        let open = !filter.isEmpty || expanded.contains(group.id)
        let canExpand = !group.domains.isEmpty && filter.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { toggle(group.id) } label: {
                    HStack(spacing: 13) {
                        DashboardIcon(symbol: group.icon.0, color: group.icon.1)
                        Text(group.name).font(.system(size: 15, weight: .semibold))
                        Text(group.index == nil ? "默认规则" : "\(group.domains.count) 个域名后缀")
                            .font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                        Spacer()
                    }.frame(height: 62).contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsHitTesting(canExpand)
                .accessibilityLabel(canExpand ? (open ? "折叠 " : "展开 ") + group.name : group.name)
                if model.locked || model.mode == .automatic {
                    DashboardBadge(title: group.label, symbol: group.outbound == "local" ? "network" :
                        (group.outbound == "preset" ? "arrow.triangle.branch" : "arrow.up.right"), color: group.badgeColor)
                } else {
                    LocalSegments(title: group.name, selection: model.route(group.index),
                                  choices: [("direct", "直连"), ("local", "MyIP")]).frame(width: 148)
                }
                if canExpand {
                    LocalIconButton(symbol: open ? "chevron.up" : "chevron.down",
                                    label: (open ? "折叠 " : "展开 ") + group.name) {
                        toggle(group.id)
                    }.accessibilityHidden(true)
                } else { Color.clear.frame(width: 28, height: 1) }
            }
            if open && !group.domains.isEmpty {
                LocalDivider()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 14)], spacing: 5) {
                    ForEach(group.domains, id: \.self) { domain in domainRow(domain) }
                }.padding(.vertical, 12)
            }
        }.padding(.horizontal, 18).dashboardCard()
    }

    private func domainRow(_ domain: String) -> some View {
        let hover = domain == hovered
        func copy() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(domain, forType: .string)
        }
        return HStack(spacing: 9) {
            Image(systemName: "globe").foregroundStyle(XDialPalette.textSecondary)
            Text(domain).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(domain)
            Spacer(minLength: 3)
            LocalIconButton(symbol: "doc.on.doc", label: "复制 \(domain)", action: copy)
        }
        .font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 4).frame(height: 34)
        .background(hover ? XDialPalette.selection.opacity(0.08) : XDialPalette.elevated,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { inside in
            if inside { hovered = domain } else if hover { hovered = nil }
        }
        .contextMenu { Button("复制域名", action: copy) }
    }
}

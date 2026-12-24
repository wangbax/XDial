import SwiftUI

struct RouteGroup: Identifiable {
    let name: String
    let index: Int?
    var domains: [DomainRoute]
    var fallback: String?
    var id: String { name }

    private var exits: [String] {
        if let fallback { return [fallback] }
        var result: [String] = []
        for row in domains {
            for exit in [row.outbound, row.alternative].compactMap({ $0 }) where !result.contains(exit) {
                result.append(exit)
            }
        }
        return result
    }

    var label: String { exits.map(DomainRoute.label).joined(separator: " / ") }
    var badgeColor: Color { Self.color(for: exits.count == 1 ? exits.first : nil) }
    var symbol: String {
        guard exits.count == 1 else { return "arrow.triangle.branch" }
        switch exits.first {
        case "local": return "network"
        case "vpn": return "lock.shield"
        default: return exits.first?.hasPrefix("socks:") == true ? "network" : "arrow.up.right"
        }
    }

    static func color(for exit: String?) -> Color {
        switch exit {
        case "local": XDialPalette.accent
        case "vpn": XDialPalette.duration
        case "direct": XDialPalette.download
        default: exit?.hasPrefix("socks:") == true ? XDialPalette.accent : XDialPalette.textSecondary
        }
    }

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = Set<String>()
    @State private var initialExpansion = true
    @State private var hovered: String?
    @State private var copied: (domain: String, change: Int)?

    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func groups(for model: LocalProxyModel) -> [RouteGroup] {
        let proxyName = model.upstream?.name
        if model.mode == .automatic {
            guard let choice = model.selection, let scenario = model.currentScenario,
                  let services = scenario.services else { return [] }
            var result = services.enumerated().map { i, service in
                RouteGroup(name: service.name, index: i,
                           domains: service.routes(usesProxyOverride: choice.usesProxyOverride, proxyName: proxyName))
            }
            result.append(RouteGroup(name: "其他请求", index: nil, domains: [], fallback: scenario.defaultOutbound ?? ""))
            return result
        }
        guard model.usesAI, let scene = model.scene else { return [] }
        var result: [RouteGroup] = []
        for (i, binding) in scene.bindings.enumerated() {
            guard let rule = model.profile.ruleSets.first(where: { $0.id == binding.ruleSetID }) else { continue }
            let exit = DomainRoute.displayExit(binding.lineID, proxyName: proxyName)
            let rows = rule.domains.map { DomainRoute(domain: $0, outbound: exit) }
            result.append(RouteGroup(name: rule.name, index: i, domains: rows))
        }
        let fallback = model.mode == .company ? model.currentScenario?.defaultOutbound : scene.defaultLineID
        if let fallback {
            result.append(RouteGroup(name: "其他请求", index: nil, domains: [],
                                     fallback: DomainRoute.displayExit(fallback, proxyName: proxyName)))
        }
        return result
    }

    private func matching(_ group: RouteGroup) -> RouteGroup? {
        if filter.isEmpty || group.name.localizedCaseInsensitiveContains(filter) { return group }
        if group.domains.isEmpty { return group.label.localizedCaseInsensitiveContains(filter) ? group : nil }
        var result = group
        result.domains = group.domains.filter {
            $0.domain.localizedCaseInsensitiveContains(filter) || $0.label.localizedCaseInsensitiveContains(filter)
        }
        return result.domains.isEmpty ? nil : result
    }

    var body: some View {
        VStack(spacing: 12) {
            contextCard
            if model.mode == .automatic && model.selection == nil {
                DashboardEmpty(symbol: "globe.asia.australia", title: "自动选场景", detail: model.surveyStatus)
                    .dashboardCard()
            } else if model.mode == .automatic && model.currentScenario?.services == nil {
                DashboardEmpty(symbol: "exclamationmark.triangle", title: "暂时无法读取域名规则", detail: "可在连接日志中查看实际出口。")
                    .dashboardCard()
            } else if model.mode == .globalProxy && !model.nodes.isEmpty {
                let lines = model.nodes.filter {
                    filter.isEmpty || "\($0.name) \($0.socksServer):\($0.socksPort)".localizedCaseInsensitiveContains(filter)
                }
                choices("代理线路", items: lines) { line in
                    choiceRow(icon: "network", name: line.name,
                              detail: "\(line.socksServer):\(String(line.socksPort))", selected: model.selectedID == line.id) {
                        if !model.select(line) { model.message = "线路不可用。" }
                    }
                }
            } else if !model.usesAI && model.mode == .company {
                let scenes = model.scenarios.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
                choices("公司场景", items: scenes) { scene in
                    choiceRow(icon: scene.vpn ? "lock.shield" : "building.2", name: scene.name,
                              detail: "\(scene.rules) 组规则  ·  默认\(DomainRoute.label(scene.defaultOutbound ?? ""))  ·  \(scene.vpn ? "需要 VPN" : "无需 VPN")",
                              selected: model.scenarioID == scene.id) {
                        model.chooseScenario(scene.id)
                    }
                }
            } else if model.mode != .automatic && model.scene == nil {
                DashboardEmpty(symbol: "network", title: "请选择代理线路", detail: "在「配置 → 代理线路」中添加或导入 SOCKS5 线路。")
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
        .task(id: copied?.change) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            copied = nil
        }
    }

    private var summary: String {
        switch model.mode {
        case .automatic:
            guard model.selection != nil else { return "根据 Wi-Fi 和直连出口自动选择场景" }
            if model.needsUpstream && model.upstream == nil { return "请先在「配置 → 代理线路」中添加 SOCKS5 线路。下方显示配置的出口。" }
            let groups = Self.groups(for: model)
            if groups.contains(where: { $0.domains.contains { $0.alternative != nil } }) {
                return "展开查看域名出口和可能改道的条件。可在连接日志中核对实际出口。"
            }
            return groups.filter { $0.index != nil }.map { "\($0.name) → \($0.label)" }.joined(separator: "    ·    ")
        case .ai:
            guard let line = model.upstream else { return "可按服务选择直连或代理线路。" }
            return "按服务选择直连或「\(line.name)」，未命中的请求使用默认规则。"
        case .company:
            let exit = DomainRoute.label(model.currentScenario?.defaultOutbound ?? "")
            let policy = model.includeAI ? "AI 服务优先使用自选出口。" : "可在网络控制中开启 AI 分流。"
            return "未命中规则时使用\(exit)。\(policy)"
        case .globalProxy:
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
                Text(summary).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                    .lineLimit(2).help(summary)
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
                    Text(name).font(.system(size: 14, weight: .semibold)).help(name)
                    Text(detail).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary).help(detail)
                }.lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(selected ? XDialPalette.selection : XDialPalette.divider)
            }
            .padding(18).contentShape(Rectangle())
        }
        .buttonStyle(LocalPressStyle(scale: 0.985)).disabled(model.locked).dashboardCard()
        .overlay { if selected { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(XDialPalette.selection) } }
        .interactionMotion(LocalMotion.release, value: selected)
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
                    withAnimation(reduceMotion ? nil : LocalMotion.disclosure) {
                        if all { expanded.removeAll() } else { expanded = ids }
                    }
                } label: {
                    Label(all ? "全部折叠" : "全部展开", systemImage: all ? "chevron.up" : "chevron.down")
                        .foregroundStyle(XDialPalette.accent)
                }.buttonStyle(LocalPressStyle())
            }
        }.font(.system(size: 12, weight: .medium)).frame(height: 21).padding(.horizontal, 6)
    }

    private func toggle(_ id: String) {
        withAnimation(reduceMotion ? nil : LocalMotion.disclosure) {
            if !expanded.insert(id).inserted { expanded.remove(id) }
        }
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
                        Text(group.index == nil ? "未命中任何规则时" : "\(group.domains.count) 个域名后缀")
                            .font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                        Spacer()
                    }.frame(height: 62).contentShape(Rectangle())
                }
                .buttonStyle(LocalPressStyle(scale: 0.988)).allowsHitTesting(canExpand)
                .accessibilityLabel(canExpand ? (open ? "折叠 " : "展开 ") + group.name : group.name)
                if model.locked || model.mode == .automatic || (model.mode == .company && group.index == nil) {
                    DashboardBadge(title: group.label, symbol: group.symbol, color: group.badgeColor)
                        .frame(maxWidth: 240, alignment: .trailing).help(group.label)
                } else {
                    LocalSegments(title: group.name, selection: model.route(group.index),
                                  choices: [("direct", "直连"), ("local", model.upstream?.name ?? "未选择代理")])
                        .frame(width: 210)
                }
                if canExpand {
                    LocalIconButton(symbol: "chevron.down",
                                    label: (open ? "折叠 " : "展开 ") + group.name, rotation: open ? 180 : 0) {
                        toggle(group.id)
                    }.accessibilityHidden(true)
                } else { Color.clear.frame(width: 28, height: 1) }
            }
            if open && !group.domains.isEmpty {
                LocalDivider()
                let wide = group.domains.contains { $0.alternative != nil || $0.domain.count > 30 || $0.label.count > 6 }
                LazyVGrid(columns: [GridItem(wide ? .flexible() : .adaptive(minimum: 334), spacing: 14)], spacing: 5) {
                    ForEach(group.domains) { route in domainRow(route) }
                }.padding(.vertical, 12)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -6)))
            }
        }.clipped().padding(.horizontal, 18).dashboardCard()
    }

    private func domainRow(_ route: DomainRoute) -> some View {
        let domain = route.domain
        let hover = domain == hovered
        func copy() {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(domain, forType: .string) {
                copied = (domain, NSPasteboard.general.changeCount)
            }
        }
        return HStack(spacing: 9) {
            Image(systemName: "globe").foregroundStyle(XDialPalette.textSecondary)
            Text(domain).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(domain)
            Spacer(minLength: 3)
            DashboardBadge(title: route.label, color: RouteGroup.color(for: route.outbound))
                .frame(maxWidth: 260, alignment: .trailing).help(route.label)
                .accessibilityLabel("\(domain) → \(route.label)")
            LocalIconButton(symbol: copied?.domain == domain ? "checkmark" : "doc.on.doc", label: "复制 \(domain)", action: copy)
        }
        .font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 4).frame(height: 34)
        .background(hover ? XDialPalette.selection.opacity(0.08) : XDialPalette.elevated,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .interactionMotion(LocalMotion.hover, value: hover)
        .onHover { inside in
            if inside { hovered = domain } else if hover { hovered = nil }
        }
        .contextMenu { Button("复制域名", action: copy) }
    }
}

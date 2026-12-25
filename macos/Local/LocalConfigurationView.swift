import SwiftUI

enum ConfigurationTab: String, CaseIterable {
    case lines = "代理线路", scenes = "场景", rules = "规则集"
}

private enum EditItem: Identifiable {
    case line(Line), scene(Scenario), rule(ManagedRule)
    var id: String {
        switch self {
        case .line(let v): v.id
        case .scene(let v): v.id
        case .rule(let v): v.id
        }
    }
    var name: String {
        switch self {
        case .line(let v): v.name
        case .scene(let v): v.name
        case .rule(let v): v.name
        }
    }
}

struct LocalConfigurationView: View {
    @ObservedObject var model: LocalProxyModel
    @Binding var tab: ConfigurationTab
    let query: String
    @State private var editor: EditItem?
    @State private var removal: EditItem?

    private var plan: LocalPlan { model.plan }
    private var editable: Bool { model.configurationReady && !model.locked }
    private var info: (String, String, String) {
        switch tab {
        case .lines: ("network", "线路库", "全局代理和 AI 分流使用选中的 SOCKS5 线路。场景规则可另选线路。")
        case .scenes: ("square.stack.3d.up.fill", "自动场景", "优先匹配 Wi-Fi，再按出口地区选择。星号 * 表示其余地区。")
        case .rules: ("arrow.triangle.branch", "匹配规则", "预置规则随应用更新。自定义域名或网段后，在场景中绑定出口并排序。")
        }
    }

    private func matches(_ text: String) -> Bool {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter.isEmpty || text.localizedCaseInsensitiveContains(filter)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                LocalSegments(title: "配置", selection: $tab, choices: ConfigurationTab.allCases.map { ($0,$0.rawValue) },
                              prominent:true).frame(width: 302)
                Spacer()
                if model.configuring {
                    ProgressView().controlSize(.small)
                } else if !model.configurationReady {
                    Button("重新载入") { model.loadConfiguration() }.buttonStyle(LocalActionStyle())
                } else if model.running {
                    DashboardBadge(title: "停止后可编辑", symbol:"lock", color:XDialPalette.textSecondary)
                } else {
                    if tab == .lines {
                        Button("从文件导入…") { model.chooseFile() }.buttonStyle(LocalActionStyle())
                    }
                    Button(action: add) {
                        Label(tab == .lines ? "添加线路" : tab == .scenes ? "添加场景" : "新建规则", systemImage:"plus")
                    }.buttonStyle(LocalActionStyle(prominent:true)).disabled(!editable)
                }
            }
            HStack(spacing: 14) {
                DashboardIcon(symbol:info.0, size:42)
                VStack(alignment:.leading, spacing:5) {
                    Text(info.1).font(.system(size:15, weight:.bold))
                    Text(info.2).font(.system(size:12)).foregroundStyle(XDialPalette.textSecondary)
                }
                Spacer()
                DashboardBadge(title: tab == .lines ? "本机钥匙串" : tab == .scenes ? "\(plan.scenarios.count) 个场景" : "\(plan.availableRules.count) 组规则",
                               symbol: tab == .lines ? "key.fill" : nil)
            }.padding(16).dashboardCard()
            ScrollView {
                LazyVStack(spacing: 9) { rows }.padding(.horizontal,1).padding(.bottom,6)
            }.id(tab).dashboardEntrance()
        }
        .alert("删除「\(removal?.name ?? "")」？", isPresented: Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),
               presenting:removal) { item in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { delete(item) }
        } message: { _ in Text("删除会同时移除这项配置及其关联的本机认证信息。") }
        .sheet(item:$editor) { item in
            ConfigurationEditor(model:model,item:item).dashboardEntrance()
        }
    }

    @ViewBuilder private var rows: some View {
        switch tab {
        case .lines:
            let lines = plan.lines.filter { matches([$0.name,$0.socksServer,$0.vpnServer, $0.type].joined(separator:" ")) }
            if lines.isEmpty { empty }
            ForEach(lines) { line in
                let socks = line.type == "socks"
                let vpn = line.type == "vpn"
                let selected = line.id == model.selectedID
                let detail = socks ? "SOCKS5  ·  \(line.socksServer):\(line.socksPort)" : vpn ? "公司 VPN  ·  " + line.vpnServer : "直连  ·  使用当前网络"
                row(vpn ? "lock.shield.fill" : socks ? "globe" : "arrow.up.right", line.name, detail,
                    color: vpn ? XDialPalette.duration : socks ? XDialPalette.accent : XDialPalette.download) {
                    if selected { DashboardBadge(title:"已选用", symbol:"checkmark") }
                    else if socks {
                        Button("选用") {
                            if !model.select(line) { model.message = "线路不可用。" }
                        }.buttonStyle(LocalActionStyle()).disabled(!editable)
                            .accessibilityLabel("选用 " + line.name)
                    }
                    if socks || vpn { actions(.line(line)) }
                    else { DashboardBadge(title:"系统", color:XDialPalette.textSecondary) }
                }
            }
        case .scenes:
            let scenes = plan.scenarios.filter { matches(([$0.name] + $0.matchSSIDs + plan.regionList($0.id)).joined(separator:" ")) }
            if scenes.isEmpty { empty }
            ForEach(scenes) { scene in
                let regions = plan.regionList(scene.id)
                let destination = plan.line(scene.defaultLineID)?.name ?? "未选择"
                let wifi = scene.matchSSIDs.isEmpty ? "" : "  ·  \(scene.matchSSIDs.count) 个 Wi-Fi"
                row(scene.matchSSIDs.isEmpty ? "map" : "wifi", scene.name,
                    "默认\(destination)  ·  \(scene.bindings.count) 组分流\(wifi)") {
                    if model.scenarioID == scene.id && (model.mode == .automatic || model.mode == .company) {
                        DashboardBadge(title:"当前", symbol:"checkmark")
                    }
                    if !regions.isEmpty {
                        DashboardBadge(title: regions.joined(separator:" / "),color:XDialPalette.download).frame(maxWidth:122)
                    }
                    LocalIconButton(symbol:"doc.on.doc",label:"复制场景 " + scene.name) {
                        var copy = scene
                        copy.id = UUID().uuidString
                        copy.name += " 副本"
                        copy.matchSSIDs = []
                        editor = .scene(copy)
                    }.disabled(!editable)
                    actions(.scene(scene))
                }
            }
        case .rules:
            let rules = plan.availableRules.filter { matches(([$0.name] + ($0.domains ?? []) + ($0.cidrs ?? [])).joined(separator:" ")) }
            if rules.isEmpty { empty }
            ForEach(rules) { rule in
                let user = plan.custom?.contains(where: { $0.id == rule.id }) == true
                let count = plan.scenarios.filter { $0.bindings.contains(where:{ $0.ruleSetID == rule.id }) }.count
                let detail = user ? ((rule.domains ?? []) + (rule.cidrs ?? [])).joined(separator:"  ·  ") : "内置匹配条件"
                row(user ? "text.badge.plus" : "folder.fill", rule.name, detail) {
                    DashboardBadge(title:"\(count) 个场景引用",color:XDialPalette.textSecondary)
                    if user { actions(.rule(rule)) } else { DashboardBadge(title:"预置") }
                }
            }
        }
    }

    private var empty: some View {
        DashboardEmpty(symbol:"magnifyingglass", title:"没有匹配的配置",detail:"试试其他名称或清空搜索。")
            .frame(height:180).dashboardCard()
    }

    private func row<Actions: View>(_ icon: String,_ name: String,_ detail: String,
                                    color: Color = XDialPalette.accent, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 12) {
            DashboardIcon(symbol:icon,color:color)
            VStack(alignment:.leading,spacing:5) {
                Text(name).font(.system(size:14,weight:.semibold)).lineLimit(1).truncationMode(.middle).help(name)
                Text(detail).foregroundStyle(XDialPalette.textSecondary).font(.system(size:12))
                    .lineLimit(1).truncationMode(.middle).help(detail)
            }
            Spacer(minLength:6)
            actions()
        }.padding(.horizontal,18).frame(height:74).dashboardCard()
    }

    private func actions(_ item: EditItem) -> some View {
        HStack(spacing:4) {
            LocalIconButton(symbol:"pencil",label:editable ? "编辑 " + item.name : "查看 " + item.name) {
                model.message = nil
                editor = item
            }
            LocalIconButton(symbol:"trash",label:"删除 " + item.name) {
                switch item {
                case .line(let l) where !plan.usedBy(l.id).isEmpty:
                    model.message = "请先替换场景中的这条线路：" + plan.usedBy(l.id).joined(separator:"、")
                case .rule(let r) where plan.scenarios.contains(where:{ $0.bindings.contains(where:{ $0.ruleSetID == r.id }) }):
                    model.message = "请先移除场景中对该规则的引用。"
                case .scene where plan.scenarios.count == 1:
                    model.message = "至少需要保留一个场景。"
                default: removal = item
                }
            }.disabled(!editable)
        }
    }

    private func add() {
        model.message = nil
        switch tab {
        case .lines: editor = .line(Line(id:"managed-" + UUID().uuidString, name:"", type:"socks"))
        case .scenes: editor = .scene(Scenario(id:UUID().uuidString,name:"",defaultLineID:plan.directID))
        case .rules: editor = .rule(ManagedRule())
        }
    }

    private func delete(_ item: EditItem) {
        var next = plan
        switch item {
        case .line: next.lines.removeAll { $0.id == item.id }
        case .scene:
            next.scenarios.removeAll { $0.id == item.id }
            next.officeIDs?.removeAll { $0 == item.id }
            next.regions = next.regions.filter { $0.value != item.id }
            if next.preferred == item.id, let first = next.scenarios.first { next.preferred = first.id }
        case .rule: next.custom?.removeAll { $0.id == item.id }
        }
        model.save(next)
    }
}

private struct ConfigurationEditor: View {
    @ObservedObject var model: LocalProxyModel
    let item: EditItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var name: String
    @State private var kind = "socks"
    @State private var server = ""
    @State private var port = "1080"
    @State private var username = ""
    @State private var password = ""
    @State private var passwordReentered = false
    @State private var ssids = ""
    @State private var office = false
    @State private var regions = ""
    @State private var fallback = ""
    @State private var bindings = [RuleBinding]()
    @State private var domains = ""
    @State private var cidrs = ""
    @State private var warning = ""

    init(model: LocalProxyModel, item: EditItem) {
        self.model = model
        self.item = item
        _name = State(initialValue:item.name)
        switch item {
        case .line(let l):
            _kind = State(initialValue:l.type)
            _server = State(initialValue:l.type == "vpn" ? l.vpnServer : l.socksServer)
            _port = State(initialValue:String(l.socksPort))
            _username = State(initialValue:l.socksUsername)
            _password = State(initialValue:l.socksPassword)
        case .scene(let s):
            _ssids = State(initialValue:s.matchSSIDs.joined(separator:"\n"))
            _office = State(initialValue:model.plan.officeIDs?.contains(s.id) == true)
            _regions = State(initialValue:model.plan.regionList(s.id).joined(separator:", "))
            _fallback = State(initialValue:s.defaultLineID)
            _bindings = State(initialValue:s.bindings)
        case .rule(let r):
            _domains = State(initialValue:(r.domains ?? []).joined(separator:"\n"))
            _cidrs = State(initialValue:(r.cidrs ?? []).joined(separator:"\n"))
        }
    }

    private var title: (String,String,String) {
        switch item {
        case .line: ("network","代理线路","SOCKS5 认证信息仅保存在本机钥匙串。公司 VPN 登录信息仅用于连接。")
        case .scene: ("square.stack.3d.up.fill","场景配置","由上到下匹配，第一条命中的规则决定出口。每个场景可使用一个 VPN 网关。")
        case .rule: ("arrow.triangle.branch","自定义规则","每行一个域名后缀或 CIDR 网段，至少填写一项。")
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            FormHeader(symbol:title.0,title:title.1,subtitle:title.2)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    VStack(spacing:0) {
                        FormRow(name:"名称") { TextField("名称",text:$name,prompt:Text("输入名称")) }
                        switch item {
                        case .line: lineFields
                        case .scene:
                            LocalDivider()
                            FormRow(name:"其他流量") { exitPicker($fallback) }
                        case .rule: EmptyView()
                        }
                    }.padding(.horizontal,16).padding(.vertical,4).dashboardCard()
                    switch item {
                    case .scene: sceneFields
                    case .rule:
                        textBlock("域名后缀", text:$domains, hint:"example.com")
                        textBlock("IP 网段", text:$cidrs, hint:"192.0.2.0/24")
                    case .line: EmptyView()
                    }
                }.padding(2).disabled(model.locked)
            }.frame(maxHeight: editorHeight)
            if let issue = warning.isEmpty ? model.message : warning {
                Text(issue).font(.caption).foregroundStyle(XDialPalette.warning).lineLimit(3)
            }
            HStack {
                if model.configuring { ProgressView().controlSize(.small); Text("保存中…").font(.caption) }
                Spacer()
                Button(model.running ? "完成" : "取消") { dismiss() }
                    .buttonStyle(LocalActionStyle()).keyboardShortcut(.cancelAction).disabled(model.configuring)
                if !model.running {
                    Button("保存",action:save).buttonStyle(LocalActionStyle(prominent:true)).keyboardShortcut(.defaultAction)
                        .disabled(model.locked || trimmed(name).isEmpty)
                }
            }
        }.padding(22).frame(width:580)
            .background(XDialPalette.canvas).tint(XDialPalette.accent)
            .interactiveDismissDisabled(model.configuring)
    }

    private var editorHeight: CGFloat {
        switch item { case .scene: 372; case .line: kind == "vpn" ? 166 : 284; case .rule: 304 }
    }

    @ViewBuilder private var lineFields: some View {
        LocalDivider()
        FormRow(name:"协议") {
            LocalSegments(title:"协议",selection:$kind,choices:[("socks","SOCKS5"),("vpn","公司 VPN")])
                .disabled(model.plan.line(item.id) != nil)
        }
        LocalDivider()
        FormRow(name:"服务器") {
            TextField("服务器",text:$server,prompt:Text(kind == "vpn" ? "vpn.example.com:443" : "域名或 IP 地址"))
        }
        if kind == "socks" {
            LocalDivider()
            FormRow(name:"端口") { TextField("端口",text:$port) }
            LocalDivider()
            FormRow(name:"用户名") { TextField("用户名",text:$username,prompt:Text("可选")) }
            LocalDivider()
            FormRow(name:"密码") {
                SecureField("密码",text:$password,prompt:Text("可选"))
                    .onChange(of: password) { _, value in
                        if value.isEmpty { passwordReentered = true }
                    }
            }
        }
    }

    private var sceneFields: some View {
        Group {
            HStack(alignment:.top,spacing:12) {
                textBlock("Wi-Fi 名称",text:$ssids,hint:"每行一个，优先于地区",height:50)
                textBlock("出口地区",text:$regions,hint:"如 CN, HK, MO 或 *",height:50)
            }
            Toggle("将匹配的 Wi-Fi 视为公司网络", isOn:$office)
                .toggleStyle(.switch).controlSize(.small).font(.system(size:12)).padding(.horizontal,4)
            HStack {
                Text("分流顺序").font(.headline)
                Spacer()
                let free = model.plan.availableRules.filter { rule in !bindings.contains(where:{ $0.ruleSetID == rule.id }) }
                Menu("添加规则") {
                    ForEach(free) { rule in
                        Button(rule.name) { animate { bindings.append(RuleBinding(ruleSetID:rule.id,lineID:fallback)) } }
                    }
                }.fixedSize().disabled(free.isEmpty)
            }.padding(.horizontal,4)
            VStack(spacing:0) {
                if bindings.isEmpty { Text("未添加规则，使用默认出口。").foregroundStyle(XDialPalette.textSecondary).padding(12) }
                ForEach(bindings) { binding in
                    if let i = bindings.firstIndex(where: { $0.id == binding.id }) {
                        if i > 0 { LocalDivider() }
                        bindingRow(binding,i)
                    }
                }
            }.padding(.horizontal,12).dashboardCard()
            DashboardNote(text:"自动模式下，连接公司 Wi-Fi 或出口在中国大陆、香港、澳门时，Gemini 和 Claude 优先使用所选代理线路。")
        }
    }

    private func bindingRow(_ row: RuleBinding,_ i: Int) -> some View {
        let label = model.plan.availableRules.first { $0.id == row.ruleSetID }?.name ?? "不可用"
        let route = Binding<String>(get:{ bindings.first(where:{ $0.id == row.id })?.lineID ?? row.lineID },
                                    set:{ value in
            if let index = bindings.firstIndex(where:{ $0.id == row.id }) { bindings[index].lineID = value }
        })
        return HStack(spacing:5) {
            Text(String(i+1)).monospacedDigit().foregroundStyle(XDialPalette.textSecondary).frame(width:20)
            Text(label).lineLimit(1).help(label)
            Spacer()
            exitPicker(route).frame(width:160)
            LocalIconButton(symbol:"arrow.up",label:"上移 " + label) {
                move(row, by: -1)
            }.disabled(i == 0)
            LocalIconButton(symbol:"arrow.down",label:"下移 " + label) {
                move(row, by: 1)
            }.disabled(i + 1 == bindings.count)
            LocalIconButton(symbol:"minus.circle",label:"移除 " + label) {
                animate { bindings.removeAll { $0.id == row.id } }
            }
        }.frame(height:42).font(.system(size:12))
    }

    private func move(_ row: RuleBinding, by offset: Int) {
        guard let current = bindings.firstIndex(where:{ $0.id == row.id }),
              bindings.indices.contains(current + offset) else { return }
        animate { bindings.swapAt(current, current + offset) }
    }

    private func exitPicker(_ target: Binding<String>) -> some View {
        Picker("出口线路",selection:target) {
            ForEach(model.plan.lines) { line in Text(line.name).tag(line.id) }
        }.labelsHidden()
    }

    private func textBlock(_ title:String,text:Binding<String>,hint:String,height:CGFloat = 68) -> some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(hint).foregroundStyle(XDialPalette.textSecondary).lineLimit(1)
            }.font(.system(size:12))
            TextEditor(text:text).scrollContentBackground(.hidden).font(.system(size:13))
                .frame(height:height).accessibilityLabel(title)
        }.padding(12).dashboardCard()
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : LocalMotion.disclosure, change)
    }

    private func trimmed(_ value:String) -> String { value.trimmingCharacters(in:.whitespacesAndNewlines) }
    private func entries(_ value:String) -> [String] {
        value.components(separatedBy:CharacterSet(charactersIn:",，\n")).map(trimmed).filter { !$0.isEmpty }
    }

    private func save() {
        var next = model.plan
        warning = ""
        let label = trimmed(name)
        switch item {
        case .line(let original):
            guard !next.lines.contains(where: { $0.id != item.id && $0.name == label }) else { warning = "线路名称已存在。"; return }
            let host = trimmed(server)
            guard !host.isEmpty else { warning = "请输入服务器地址。"; return }
            var line = Line(id:item.id,name:label,type:kind)
            if kind == "vpn" { line.vpnServer = host }
            else {
                guard let number = Int(port), (1...65535).contains(number), username.isEmpty == password.isEmpty else {
                    warning = "请检查端口。用户名和密码需同时填写或同时留空。"; return
                }
                if !original.socksPassword.isEmpty && (original.socksServer != host || original.socksPort != number)
                    && original.socksPassword == password && !passwordReentered {
                    warning = "地址已变更，请清空并重新输入密码，或移除认证信息。"; return
                }
                line.socksServer = host; line.socksPort = number
                line.socksUsername = username; line.socksPassword = password
            }
            if let i = next.lines.firstIndex(where:{ $0.id == line.id }) { next.lines[i] = line }
            else { next.lines.append(line) }
        case .scene(var scene):
            guard !next.scenarios.contains(where:{ $0.id != item.id && $0.name == label }) else { warning = "场景名称已存在。"; return }
            scene.name = label
            scene.matchSSIDs = ssids.components(separatedBy:.newlines).map(trimmed).filter { !$0.isEmpty }
            scene.defaultLineID = fallback
            scene.bindings = bindings
            next.officeIDs?.removeAll { $0 == scene.id }
            if office { next.officeIDs?.append(scene.id) }
            next.regions = next.regions.filter { $0.value != scene.id }
            for key in entries(regions.uppercased()) {
                guard key == "*" || (key.count == 2 && Locale.Region.isoRegions.contains(where: { $0.identifier == key })) else {
                    warning = "请使用两位地区代码或 *。"; return
                }
                if let other = next.regions[key], let existing = next.scenarios.first(where: { $0.id == other }) {
                    warning = "\(key) 已由「\(existing.name)」匹配，请先移除原绑定。"; return
                }
                next.regions[key] = scene.id
            }
            if let i = next.scenarios.firstIndex(where:{ $0.id == scene.id }) { next.scenarios[i] = scene }
            else { next.scenarios.append(scene) }
        case .rule(var rule):
            guard !next.availableRules.contains(where:{ $0.id != item.id && $0.name == label }) else {
                warning = "规则名称已存在。"; return
            }
            rule.name = label
            rule.domains = entries(domains.lowercased())
            rule.cidrs = entries(cidrs)
            var rules = next.custom ?? []
            if let i = rules.firstIndex(where:{ $0.id == rule.id }) { rules[i] = rule }
            else { rules.append(rule) }
            next.custom = rules
        }
        model.save(next) { dismiss() }
    }
}

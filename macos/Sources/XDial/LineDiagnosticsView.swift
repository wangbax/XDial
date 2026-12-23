import SwiftUI

@MainActor
protocol LineDiagnosticsSource: ObservableObject {
    var diagnosticLines: [Line] { get }
    var diagnosticTransaction: String? { get }
    func tr(_ zh: String, _ en: String) -> String
    func allowDiagnosticsProbe() -> Bool
    func diagnosticConnections(transactionID: String, enabled: Bool) async throws -> [ProviderConnectionEntry]
    func diagnosticLineName(_ id: String) -> String?
    func diagnosticRuleName(_ entry: ProviderConnectionEntry) -> String?
}

#if !XDIAL_LOCAL
extension AppState: LineDiagnosticsSource {
    var diagnosticLines: [Line] { editingRecord.profile.lines }
    var diagnosticTransaction: String? { isConnected ? engine.connectionReport?.transactionID : nil }

    func allowDiagnosticsProbe() -> Bool {
        guard dataUseNoticeAccepted else { presentDataUseNotice(); return false }
        return true
    }

    func diagnosticConnections(transactionID: String, enabled: Bool) async throws -> [ProviderConnectionEntry] {
        try await TransparentProxyManager.shared.connectionLog(transactionID: transactionID, enabled: enabled)
    }

    func diagnosticLineName(_ id: String) -> String? { configurationCatalog.line(id)?.name }

    func diagnosticRuleName(_ entry: ProviderConnectionEntry) -> String? {
        guard let tag = entry.ruleSet, tag.hasPrefix("ruleset-") else { return nil }
        return configurationCatalog.rule(String(tag.dropFirst("ruleset-".count)))?.name
    }
}

enum LineDiagnosticsTab: String, Identifiable {
    case latency, log
    var id: String { rawValue }
}

struct LineDiagnosticsView: View {
    @ObservedObject var state: AppState
    @State var tab: LineDiagnosticsTab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("", selection: $tab) {
                    Text(state.tr("AI 测速", "AI latency")).tag(LineDiagnosticsTab.latency)
                    Text(state.tr("连接日志", "Connections")).tag(LineDiagnosticsTab.log)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 250)
                Spacer()
                Button(state.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if tab == .latency {
                ServiceComparison(state: state)
            } else {
                ConnectionHistory(state: state)
            }
        }
        .padding(20).frame(width: 690, height: 420)
    }
}

#endif

enum ProbeReading: Equatable {
    case measuring, failed, elapsed(Int)
}

struct ServiceComparison<Source: LineDiagnosticsSource>: View {
    @ObservedObject var state: Source
    var dashboardQuery: String? = nil
    @State private var selection = ""
    @State private var job: Task<Void, Never>?
    @State private var results: [String: ProbeReading] = [:]

    private let targets = [
        ("OpenAI", "api.openai.com"),
        ("ChatGPT", "chatgpt.com"),
        ("Gemini", "generativelanguage.googleapis.com"),
        ("Claude", "api.anthropic.com")
    ]

    private var visibleTargets: [(String, String)] {
        guard let query = dashboardQuery, !query.isEmpty else { return targets }
        return targets.filter { $0.0.localizedCaseInsensitiveContains(query) || $0.1.localizedCaseInsensitiveContains(query) }
    }

    private var choices: [Line] {
        state.diagnosticLines.filter {
            $0.enabled && ["socks", "trojan", "shadowsocks", "vmess", "anytls"].contains($0.type)
        }
    }
    private var selected: Line? { choices.first { $0.id == selection } }
    private var direct: Line { Line(id: "direct", name: "Direct", type: "direct") }

    var body: some View {
        Group {
            #if XDIAL_LOCAL
            DaylightLatency(targets: visibleTargets, choices: choices, selection: $selection, results: results,
                            busy: job != nil, toggle: { if job != nil { stop() } else { start() } })
            #else
            comparison
            #endif
        }
        .onAppear { selection = choices.first(where: { $0.type == "socks" })?.id ?? choices.first?.id ?? "" }
        .onChange(of: selection) { results.removeAll() }
        .onDisappear { stop() }
    }

    #if !XDIAL_LOCAL
    private var comparison: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker(state.tr("对比线路", "Compare"), selection: $selection) {
                    Text(state.tr("仅直连", "Direct only")).tag("")
                    ForEach(choices) { line in Text(line.name).tag(line.id) }
                }
                .frame(maxWidth: 360, alignment: .leading).disabled(job != nil)
                Spacer()
                if job != nil { ProgressView().controlSize(.small) }
                Button(job == nil ? state.tr("开始测速", "Start") : state.tr("停止", "Stop")) {
                    if job != nil { stop() } else { start() }
                }.disabled(job == nil && visibleTargets.isEmpty)
            }
            Grid(alignment: .leading, horizontalSpacing: dashboardQuery == nil ? 22 : 14,
                 verticalSpacing: dashboardQuery == nil ? 12 : 17) {
                GridRow {
                    Text(state.tr("服务", "Service"))
                    Text(state.tr("HTTPS 目标", "HTTPS host"))
                    Text(state.tr("直连", "Direct"))
                    Text(selected?.name ?? "—").lineLimit(1).truncationMode(.middle)
                }.font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(visibleTargets, id: \.1) { label, host in
                    GridRow {
                        Text(label).fontWeight(.medium)
                        Text(host).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(host)
                            .frame(maxWidth: dashboardQuery == nil ? nil : .infinity, alignment: .leading)
                        reading(host, direct.id)
                        reading(host, selection)
                    }
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
            if visibleTargets.isEmpty {
                Text(state.tr("未找到匹配的测速目标", "No matching targets")).foregroundStyle(.secondary)
            }
            Text(state.tr(
                "逐项发送不带账号信息的 HTTPS HEAD 请求，每次最多 5 秒。耗时包括建立连接和等待响应头。收到错误状态码也会计时，不能代表模型可用或生成速度。",
                "Each HTTPS HEAD request has a 5 s timeout and sends no service credentials. Times include connection and response headers, even for HTTP errors. They do not measure model access or generation speed."
            )).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func reading(_ host: String, _ id: String) -> some View {
        let label: String
        switch results[host + "/" + id] {
        case .measuring: label = "…"
        case .failed: label = state.tr("失败", "Failed")
        case .elapsed(let ms): label = "\(ms) ms"
        case nil: label = "—"
        }
        return Text(label).monospacedDigit().frame(minWidth: 68, alignment: .leading)
    }
    #endif

    private func stop() {
        job?.cancel()
        job = nil
        results = results.filter { $0.value != .measuring }
    }

    private func start() {
        guard state.allowDiagnosticsProbe() else { return }
        results.removeAll()
        let lines = [direct] + (selected.map { [$0] } ?? [])
        job = Task { @MainActor in
            for (_, host) in visibleTargets {
                for line in lines {
                    guard !Task.isCancelled else { return }
                    let key = host + "/" + line.id
                    results[key] = .measuring
                    let fact = try? await StandaloneLineLatencyService.probe(line, testURL: "https://\(host)/")
                    guard !Task.isCancelled else { return }
                    results[key] = fact?.milliseconds.map(ProbeReading.elapsed) ?? .failed
                }
            }
            job = nil
        }
    }
}

struct ConnectionHistory<Source: LineDiagnosticsSource>: View {
    @ObservedObject var state: Source
    var dashboardQuery: String? = nil
    @State private var rows: [ProviderConnectionEntry] = []
    @State private var filter = ""
    @State private var failed = false

    private var transaction: String? { state.diagnosticTransaction }

    var body: some View {
        Group {
            #if XDIAL_LOCAL
            DaylightLog(rows: rows, query: dashboardQuery ?? "", running: transaction != nil, failed: failed,
                        ruleName: ruleName, lineName: lineName, result: result)
            #else
            history
            #endif
        }
        .task(id: transaction) {
            rows = []
            failed = false
            guard let transaction else { return }
            while !Task.isCancelled {
                do {
                    let snapshot = try await state.diagnosticConnections(transactionID: transaction, enabled: true)
                    if Task.isCancelled { break }
                    failed = false
                    rows = snapshot
                } catch {
                    if Task.isCancelled { break }
                    failed = true
                }
                try? await Task.sleep(for: .seconds(1))
            }
            _ = try? await state.diagnosticConnections(transactionID: transaction, enabled: false)
        }
    }

    #if !XDIAL_LOCAL
    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dashboardQuery == nil {
                SettingsSearchField(state.tr("筛选域名或 IP", "Filter host or IP"), text: $filter)
            }
            let query = dashboardQuery ?? filter
            let matches = rows.filter { query.isEmpty || $0.host.localizedCaseInsensitiveContains(query) }
            if transaction == nil || failed {
                ContentUnavailableView(
                    failed ? state.tr("无法读取当前连接", "Connections unavailable") :
                        (dashboardQuery == nil ? state.tr("请先连接场景", "Connect a scenario first")
                            : state.tr("请先启动代理", "Start the proxy first")),
                    systemImage: "network.slash"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView(state.tr("等待新连接", "Waiting for new connections"), systemImage: "network")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView(state.tr("没有匹配的连接", "No matching connections"), systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(matches) {
                    TableColumn(state.tr("时间", "Time")) { row in
                        Text(Date(timeIntervalSince1970: Double(row.at) / 1000), style: .time)
                            .monospacedDigit()
                    }.width(74)
                    TableColumn(state.tr("目标", "Destination")) { row in
                        Text(row.host).lineLimit(1).truncationMode(.middle).help("\(row.network) · \(row.host) · \(row.port)")
                    }
                    TableColumn(state.tr("规则", "Rule")) { row in
                        Text(ruleName(row)).lineLimit(1)
                    }.width(75)
                    TableColumn(state.tr("出口", "Outbound")) { row in
                        Text(lineName(row.outbound)).lineLimit(1).help(row.outbound)
                    }.width(114)
                    TableColumn(state.tr("建连", "Dial")) { row in
                        Text(result(row)).monospacedDigit()
                            .foregroundStyle(["connected", "routed"].contains(row.result) ? Color.primary : XDialPalette.danger)
                    }.width(92)
                }.font(.caption)
            }
            Text(state.tr(
                "仅在此页打开时记录最近 40 条，离开后清空。规则编号来自 sing-box。TCP 显示建连耗时，UDP 仅显示路由。线路组显示路由时的选中成员。",
                "Only the last 40 entries are kept while this view is open. Rule numbers come from sing-box. TCP shows dial time, UDP shows routing only. Groups show the selection at routing time."
            )).font(.caption).foregroundStyle(.secondary)
        }
    }
    #endif

    private func lineName(_ tag: String) -> String {
        if tag == "direct" { return state.tr("直连", "Direct") }
        for prefix in ["proxy-", "tailscale-"] where tag.hasPrefix(prefix) {
            if let name = state.diagnosticLineName(String(tag.dropFirst(prefix.count))) { return name }
        }
        return tag
    }

    private func ruleName(_ row: ProviderConnectionEntry) -> String {
        if let name = state.diagnosticRuleName(row) { return name }
        if row.rule == 0 { return state.tr("默认", "Default") }
        return row.rule < 0 ? "—" : "#\(row.rule)"
    }

    private func result(_ row: ProviderConnectionEntry) -> String {
        let label: String
        switch row.result {
        case "connected": return "\(row.milliseconds) ms"
        case "routed": return row.network == "UDP" ? "UDP" : "…"
        case "timeout": label = state.tr("超时", "Timeout")
        case "refused": label = state.tr("拒绝", "Refused")
        case "unreachable": label = state.tr("不可达", "Unreachable")
        case "dns": label = "DNS"
        case "cancelled": label = state.tr("取消", "Cancelled")
        default: label = state.tr("失败", "Failed")
        }
        return "\(label) \(row.milliseconds) ms"
    }
}

import SwiftUI
import Charts

/// Keep reads and pruning off the main actor. The extension has its own
/// connection. SQLite serializes commits across both processes.
private actor MobileUsageReader {
    func load(_ filter: UsageFilter) throws -> UsageReport { try MobileUsageStore.open().report(filter) }
    func clear() throws { try MobileUsageStore.open().clear() }
    func limit(_ mb: Int) throws { try MobileUsageStore.open().setLimit(mb) }
    func enable(_ value: Bool) throws { try MobileUsageStore.setEnabled(value) }
}

struct MobileUsageView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var phase
    @State private var reader = MobileUsageReader()
    @State private var filter = UsageFilter()
    @State private var enabled = MobileUsageStore.enabled
    @State private var report = UsageReport()
    @State private var limit = ""
    @State private var failed = false
    @State private var updating = false
    @State private var confirmClear = false
    @State private var generation = 0

    var body: some View {
        List {
            NavigationLink {
                MobileConnectionView()
            } label: {
                Label(app.tr("实时连接日志", "Live connections"), systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("usage-connections")
            Section {
                Toggle(app.tr("按域名统计", "Record domain usage"), isOn: Binding(
                    get: { enabled },
                    set: { flag in
                        guard app.canMutateConfiguration else { return }
                        update {
                            try await reader.enable(flag)
                            enabled = flag
                        }
                    }
                ))
                .disabled(!app.canMutateConfiguration || updating)
                .accessibilityIdentifier("usage-enabled")
            } footer: {
                Text(app.tr("断开后可更改。开启后从下次连接开始，按小时保存域名、出口类型和字节数，仅存本机，不同步或备份。关闭后保留已有记录。",
                            "Change while disconnected. From the next session, hourly domain, route type and byte totals stay on this device without sync or backup. Turning off keeps existing history."))
            }
            Section {
                Picker(app.tr("时段", "Period"), selection: $filter.period) {
                    ForEach(UsagePeriod.allCases, id: \.self) { Text(period($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent(app.tr("总流量", "Total"), value: bytes(report.total.total))
                    .font(.headline.monospacedDigit())
                HStack {
                    Label(bytes(report.total.down), systemImage: "arrow.down").foregroundStyle(XDialTheme.accent)
                    Spacer()
                    Label(bytes(report.total.up), systemImage: "arrow.up").foregroundStyle(XDialTheme.warning)
                }
                .font(.subheadline.monospacedDigit())
                if report.total.total > 0 {
                    Chart(report.buckets) { item in
                        BarMark(x: .value("Time", item.label), y: .value("Bytes", item.bytes.total))
                            .foregroundStyle(XDialTheme.accent.gradient)
                            .cornerRadius(3)
                    }
                    .chartXAxis { AxisMarks(values: report.buckets.enumerated().compactMap {
                        $0.offset % max(1, (report.buckets.count + 4) / 5) == 0 ? $0.element.label : nil
                    }) }
                    .chartYAxis(.hidden)
                    .frame(height: 100)
                }
            }
            Section {
                Picker(app.tr("出口", "Route"), selection: $filter.exit) {
                    Text(app.tr("全部", "All")).tag(nil as UsageExit?)
                    ForEach([UsageExit.direct, .socks, .vpn, .other], id: \.self) { Text(exitName($0)).tag(Optional($0)) }
                }
                TextField(app.tr("筛选域名", "Filter domains"), text: $filter.query)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if report.rows.isEmpty {
                    Text(app.tr("此范围内没有记录", "No entries in this range")).foregroundStyle(.secondary)
                }
                ForEach(report.rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.host.isEmpty ? app.tr("未识别域名", "Unknown domain") : row.host)
                                .lineLimit(2).textSelection(.enabled)
                            Spacer()
                            Text(bytes(row.bytes.total)).monospacedDigit().fixedSize()
                        }
                        .font(.subheadline.weight(.medium))
                        ProgressView(value: Double(row.bytes.total), total: Double(max(1, report.peak)))
                        Text("\(exitName(row.exit))  ·  ↓ \(bytes(row.bytes.down))  ↑ \(bytes(row.bytes.up))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if filter.page > 0 || report.count > UsageFilter.pageSize {
                    HStack {
                        Button(app.tr("上一页", "Previous")) { filter.page -= 1 }.disabled(filter.page == 0)
                        Spacer()
                        Text("\(filter.page + 1)")
                        Spacer()
                        Button(app.tr("下一页", "Next")) { filter.page += 1 }
                            .disabled((filter.page + 1) * UsageFilter.pageSize >= report.count)
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text(app.tr("域名明细", "Domains"))
            }
            storage
        }
        .navigationTitle(app.tr("流量统计", "Traffic history"))
        .xdialGroupedBackground()
        .onChange(of: filter.period) { filter.page = 0 }
        .onChange(of: filter.exit) { filter.page = 0 }
        .onChange(of: filter.query) { filter.page = 0 }
        .task(id: filter) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await reload()
        }
        .task(id: phase) {
            while phase == .active && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                if enabled && app.isConnected { await reload() }
            }
        }
        .refreshable { await reload() }
        .alert(app.tr("统计存储不可用", "Traffic storage unavailable"), isPresented: $failed) { Button("OK") {} }
        .confirmationDialog(app.tr("清空所有流量历史？", "Clear all history?"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(app.tr("清空", "Clear"), role: .destructive) {
                update { try await reader.clear(); filter.page = 0 }
            }
        }
    }

    private var storage: some View {
        Section {
            LabeledContent(app.tr("已使用", "Used"), value: "\(bytes(report.diskBytes)) / \(report.limitMB) MB")
            HStack {
                Text(app.tr("上限 (MB)", "Limit (MB)"))
                TextField("1–1024", text: $limit).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("usage-limit")
                Button(app.tr("应用", "Apply")) {
                    if let n = Int(limit) { update { try await reader.limit(n) } }
                }
                .disabled(updating || !UsageDatabase.allowedMB.contains(Int(limit) ?? 0) || Int(limit) == report.limitMB)
                .buttonStyle(.borderless)
            }
            Button(app.tr("清空历史", "Clear history"), role: .destructive) { confirmClear = true }
                .disabled(updating || report.oldest == nil)
        } header: {
            Text(app.tr("本机存储", "Local storage"))
        } footer: {
            Text(app.tr("可设置 1–1024 MB。达到上限或调低上限时自动移除最早记录。",
                        "Choose 1–1024 MB. Oldest entries are removed when storage fills or the limit is lowered."))
        }
    }

    private func update(_ action: @escaping @MainActor () async throws -> Void) {
        updating = true
        Task {
            defer { updating = false }
            do { try await action(); await reload() } catch { failed = true }
        }
    }

    private func reload() async {
        generation += 1
        let request = generation
        let current = filter
        do {
            let next = try await reader.load(current)
            guard request == generation, !Task.isCancelled, current == filter else { return }
            report = next
            if limit.isEmpty || updating { limit = String(next.limitMB) }
            if next.rows.isEmpty && current.page > 0 { filter.page = 0 }
        } catch { failed = true }
    }

    private func bytes(_ count: Int64) -> String {
        let value = LocalTraffic.quantity(Double(count))
        return value.value + " " + value.unit
    }
    private func period(_ period: UsagePeriod) -> String {
        switch period {
        case .today: app.tr("今天", "Today")
        case .week: app.tr("7 天", "7 days")
        case .month: app.tr("30 天", "30 days")
        case .all: app.tr("全部", "All")
        }
    }
    private func exitName(_ exit: UsageExit) -> String {
        switch exit {
        case .direct: app.tr("直连", "Direct")
        case .socks, .selectedProxy: app.tr("代理", "Proxy")
        case .vpn: "AnyConnect"
        case .other: app.tr("其他", "Other")
        }
    }
}

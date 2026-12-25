import SwiftUI

private func formattedTraffic(_ bytes: Int64) -> String {
    let size = LocalTraffic.quantity(Double(bytes))
    return "\(size.value) \(size.unit)"
}

private extension UsageExit {
    var color: Color {
        switch self {
        case .selectedProxy, .socks: XDialPalette.accent
        case .direct: XDialPalette.download
        case .vpn: XDialPalette.duration
        case .other: XDialPalette.textSecondary
        }
    }
}

struct UsageDashboard: View {
    @ObservedObject var history: UsageHistory
    let query: String
    let clear: () -> Void
    @State private var period = UsagePeriod.today
    @State private var exit: UsageExit?
    @State private var page = 0
    @State private var report = UsageReport()
    @State private var storage = false
    @State private var readFailure = false
    @State private var retry = 0
    @State private var day = Calendar.current.startOfDay(for: Date())

    private struct Request: Equatable {
        let filter: UsageFilter
        let revision, retry: Int
        let day: Date
    }

    private var request: Request {
        Request(filter: UsageFilter(period: period, exit: exit, query: query, page: page),
                revision: history.revision, retry: retry, day: day)
    }

    var body: some View {
        VStack(spacing: 12) {
            toolbar
            if let error = history.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(XDialPalette.warning)
                    Spacer()
                    LocalIconButton(symbol: "xmark", label: "关闭统计提示") { history.dismissError() }
                }
            }
            if readFailure {
                VStack(spacing: 10) {
                    Text("暂时无法读取流量统计，请检查本机存储。")
                    Button("重新读取") { retry += 1 }.buttonStyle(LocalActionStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity).dashboardCard()
            } else {
                UsageTrend(report: report, period: period)
                    .frame(minHeight: 118, idealHeight: 148, maxHeight: 156).dashboardCard()
                destinations.frame(minHeight: 130, maxHeight: .infinity).dashboardCard()
            }
        }
        .onChange(of: period) { page = 0 }
        .onChange(of: query) { page = 0 }
        .onChange(of: exit) { page = 0 }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            day = Calendar.current.startOfDay(for: Date())
        }
        .task(id: request) {
            let filter = request.filter
            do {
                if !filter.query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                let result = try await history.read(filter)
                guard !Task.isCancelled else { return }
                if result.rows.isEmpty && filter.page > 0 { page = 0; return }
                report = result
                readFailure = false
            } catch {
                if !Task.isCancelled { readFailure = true }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            LocalSegments(title: "统计范围", selection: $period,
                          choices: UsagePeriod.allCases.map { ($0, $0.rawValue) }, prominent: true)
                .frame(width: 304)
            Menu {
                Button("全部出口") { exit = nil }
                ForEach(UsageExit.allCases, id: \.self) { line in
                    Button(line.label) { exit = line }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(exit?.label ?? "全部出口")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(exit?.color ?? XDialPalette.textSecondary)
                .padding(.horizontal, 12).frame(height: 30).background(XDialPalette.surface, in: Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize().accessibilityLabel("筛选出口")
            Spacer(minLength: 0)
            Button { storage.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "internaldrive")
                    Text("存储").fontWeight(.medium)
                    Text("\(formattedTraffic(report.diskBytes)) / \(report.limitMB) MB")
                        .monospacedDigit().foregroundStyle(XDialPalette.textSecondary)
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.system(size: 12)).padding(.horizontal, 12).frame(height: 30)
                    .background(XDialPalette.surface, in: Capsule())
            }.buttonStyle(LocalPressStyle()).help("设置存储上限或清空流量历史")
                .accessibilityLabel("管理流量存储")
                .popover(isPresented: $storage, arrowEdge: .bottom) {
                    UsageStorage(report: report, resize: history.resize, clear: clear).dashboardEntrance()
                }
        }.lineLimit(1)
    }

    private var destinations: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("域名明细").font(.system(size: 14, weight: .semibold))
                DashboardBadge(title: "\(report.count) 条", color: XDialPalette.textSecondary)
                Spacer()
                if report.count > UsageFilter.pageSize {
                    LocalIconButton(symbol: "chevron.left", label: "上一页") { page -= 1 }.disabled(page == 0)
                    Text("\(page + 1) / \((report.count - 1) / UsageFilter.pageSize + 1)").monospacedDigit()
                    LocalIconButton(symbol: "chevron.right", label: "下一页") { page += 1 }
                        .disabled((page + 1) * UsageFilter.pageSize >= report.count)
                } else {
                    Label("仅保存在本机", systemImage: "lock.fill").foregroundStyle(XDialPalette.textSecondary)
                }
            }.font(.system(size: 11)).frame(height: 43)
            HStack(spacing: 12) {
                Text("域名").padding(.leading, 4).frame(maxWidth: .infinity, alignment: .leading)
                Text("出口").frame(width: 82)
                Label("下载", systemImage: "arrow.down").frame(width: 90, alignment: .trailing)
                Label("上传", systemImage: "arrow.up").frame(width: 90, alignment: .trailing)
                Text("总流量 ↓").frame(width: 120, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            .padding(.horizontal, 8).frame(height: 26)
            LocalDivider()
            if report.rows.isEmpty {
                let searching = !query.isEmpty || exit != nil
                DashboardEmpty(symbol: searching ? "magnifyingglass" : "chart.bar",
                               title: searching ? "没有匹配的流量" : "这段时间还没有流量",
                               detail: searching ? "试试其他域名或出口。" : "只统计经 XDial 转发的数据，每 10 秒更新。")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(report.rows) { row in
                            UsageRow(row: row, peak: report.peak)
                        }
                    }
                }.id(request.filter)
            }
        }.padding(.horizontal, 18).padding(.bottom, 6)
    }
}

private struct UsageRow: View {
    let row: UsageReport.Destination
    let peak: Int64
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: row.host.isEmpty ? "questionmark.circle" : "globe")
                    .foregroundStyle(XDialPalette.textSecondary)
                Text(row.host.isEmpty ? "未识别域名" : row.host)
                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    .help(row.host.isEmpty ? "仅有 IP 或无法识别的连接不会保存地址。" : row.host)
            }.frame(maxWidth: .infinity, alignment: .leading)
            DashboardBadge(title: row.exit.label, color: row.exit.color).frame(width: 82)
            Text(formattedTraffic(row.bytes.down)).frame(width: 90, alignment: .trailing)
            Text(formattedTraffic(row.bytes.up)).frame(width: 90, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 4) {
                Text(formattedTraffic(row.bytes.total)).fontWeight(.semibold)
                GeometryReader { bounds in
                    let factor = bounds.size.width / CGFloat(max(1, peak))
                    HStack(spacing: 0) {
                        XDialPalette.download.frame(width: factor * CGFloat(row.bytes.down))
                        XDialPalette.upload.frame(width: factor * CGFloat(row.bytes.up))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(XDialPalette.divider.opacity(0.45)).clipShape(Capsule())
                }.frame(height: 4)
            }.frame(width: 120)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.horizontal, 8).frame(height: 43)
        .background(hover ? XDialPalette.elevated : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .interactionMotion(LocalMotion.hover, value: hover)
        .onHover { hover = $0 }
    }
}

private struct UsageTrend: View {
    let report: UsageReport
    let period: UsagePeriod
    @State private var hover: Date?

    var body: some View {
        let active = report.buckets.first { $0.id == hover }
        let maximum = max(1, report.buckets.map(\.bytes.total).max() ?? 0)
        let quantity = LocalTraffic.quantity(Double(report.total.total))
        return HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(period.rawValue)流量").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(XDialPalette.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(quantity.value).font(.system(size: 27, weight: .bold, design: .rounded))
                    Text(quantity.unit).font(.system(size: 14, weight: .semibold))
                }
                direction("下载", "arrow.down", report.total.down, XDialPalette.download)
                direction("上传", "arrow.up", report.total.up, XDialPalette.upload)
            }.frame(width: 166)
            Rectangle().fill(XDialPalette.divider).frame(width: 1)
            VStack(spacing: 7) {
                HStack {
                    Text("流量趋势").fontWeight(.semibold)
                    Spacer()
                    if let active {
                        Text(active.label)
                        Text("↓ \(formattedTraffic(active.bytes.down))").foregroundStyle(XDialPalette.download)
                        Text("↑ \(formattedTraffic(active.bytes.up))").foregroundStyle(XDialPalette.upload)
                    } else if report.total.total > 0 {
                        Text("最高 \(formattedTraffic(maximum))").foregroundStyle(XDialPalette.textSecondary)
                    }
                }.font(.system(size: 12))
                GeometryReader { bounds in
                    let width = bounds.size.width / CGFloat(max(report.buckets.count, 1))
                    let factor = (bounds.size.height - 2) / CGFloat(maximum)
                    ZStack(alignment: .bottomLeading) {
                        ForEach([0.0, 0.5, 1.0], id: \.self) { fraction in
                            Rectangle().fill(XDialPalette.divider.opacity(0.55)).frame(height: 1)
                                .offset(y: -fraction * (bounds.size.height - 1))
                        }
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(report.buckets) { bucket in
                                VStack(spacing: 0) {
                                    XDialPalette.upload.frame(height: CGFloat(bucket.bytes.up) * factor)
                                    XDialPalette.download.frame(height: CGFloat(bucket.bytes.down) * factor)
                                }
                                .frame(width: min(42, width * 0.62), height: max(2, CGFloat(bucket.bytes.total) * factor))
                                .background(XDialPalette.divider)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                .opacity(active == nil || hover == bucket.id ? 1 : 0.52)
                                .interactionMotion(LocalMotion.hover, value: hover)
                                .frame(width: width, height: bounds.size.height, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { hover = bucket.id } else if hover == bucket.id { hover = nil }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(bucket.label) 下载 \(formattedTraffic(bucket.bytes.down)) 上传 \(formattedTraffic(bucket.bytes.up))")
                            }
                        }
                    }
                }
                HStack(spacing: 0) {
                    let stride = max(1, (report.buckets.count + 6) / 7)
                    ForEach(report.buckets.indices, id: \.self) { i in
                        Color.clear.frame(maxWidth: .infinity).overlay {
                            if i.isMultiple(of: stride) { Text(report.buckets[i].label).fixedSize() }
                        }
                    }
                }.font(.system(size: 10)).foregroundStyle(XDialPalette.textSecondary).frame(height: 12)
            }
        }
        .monospacedDigit().padding(.horizontal, 22).padding(.vertical, 13)
        .interactionMotion(LocalMotion.disclosure, value: report.buckets.map(\.id))
        .onChange(of: period) { hover = nil }
    }

    private func direction(_ name: String, _ icon: String, _ amount: Int64, _ color: Color) -> some View {
        HStack {
            Label(name, systemImage: icon).foregroundStyle(color)
            Spacer()
            Text(formattedTraffic(amount)).fontWeight(.semibold)
        }.font(.system(size: 12))
    }
}

private struct UsageStorage: View {
    let report: UsageReport
    let resize: (Int) -> Void
    let clear: () -> Void
    @State private var text = ""
    @State private var confirmClear = false
    @State private var confirmShrink = false
    @Environment(\.dismiss) private var dismiss

    private var proposed: Int? {
        guard let mb = Int(text), UsageDatabase.allowedMB.contains(mb) else { return nil }
        return mb
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("流量存储").font(.system(size: 16, weight: .bold))
                Spacer()
                LocalIconButton(symbol: "xmark", label: "关闭存储设置") { dismiss() }
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("已使用 \(formattedTraffic(report.diskBytes))")
                    Spacer()
                    Text("上限 \(report.limitMB) MB")
                }
                ProgressView(value: min(1, Double(report.diskBytes) / Double(report.limitMB * 1_000_000)))
                    .progressViewStyle(.linear)
                if let first = report.oldest {
                    Text("最早记录  \(first.formatted(.dateTime.year().month().day().hour().minute()))")
                        .foregroundStyle(XDialPalette.textSecondary)
                }
            }.font(.system(size: 12)).monospacedDigit()
            LocalDivider()
            HStack {
                Text("存储上限").fontWeight(.medium)
                Spacer()
                TextField("1–1024", text: $text).multilineTextAlignment(.trailing)
                    .frame(width: 78).accessibilityLabel("存储上限 MB")
                Text("MB")
                Button("保存") {
                    guard let proposed else { return }
                    if report.diskBytes > Int64(proposed) * 1_000_000 { confirmShrink = true }
                    else { resize(proposed); dismiss() }
                }.buttonStyle(LocalActionStyle()).disabled(proposed == nil || proposed == report.limitMB)
            }
            Text(proposed == nil ? "请输入 1 到 1024 之间的整数。" : "可设 1–1024 MB。超过上限时，自动删除最早的记录。")
                .foregroundStyle(proposed == nil ? XDialPalette.danger : XDialPalette.textSecondary)
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            LocalDivider()
            Text("按小时保存域名、出口和上传下载量。仅存本机，不保存 IP 地址、网址路径或请求内容。")
                .font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Button(role: .destructive) { confirmClear = true } label: {
                Label("清空流量历史", systemImage: "trash").foregroundStyle(XDialPalette.danger)
            }.buttonStyle(LocalPressStyle())
        }
        .frame(width: 320).padding(20)
        .onAppear { text = String(report.limitMB) }
        .alert("缩小存储上限？", isPresented: $confirmShrink) {
            Button("取消", role: .cancel) {}
            Button("删除最早的记录", role: .destructive) {
                if let proposed { resize(proposed); dismiss() }
            }
        } message: {
            Text("将立即删除最早的记录，直到历史数据不超过 \(text) MB。删除后无法恢复。")
        }
        .alert("清空全部流量历史？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空历史", role: .destructive) { clear(); dismiss() }
        } message: {
            Text("所有时段及出口的历史都会删除，无法恢复。当前代理继续运行，后续流量会重新累计。")
        }
    }
}

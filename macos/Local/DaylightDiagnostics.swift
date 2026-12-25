import SwiftUI

struct DaylightLatency: View {
    let targets: [(String, String)]
    let choices: [Line]
    @Binding var selection: String
    let results: [String: ProbeReading]
    let busy: Bool
    let toggle: () -> Void

    private var selected: Line? { choices.first { $0.id == selection } }

    // All visible readings share a linear scale, including the direct-only case.
    private var scale: Int {
        var longest = 1
        for (_, host) in targets {
            for id in ["direct", selection] {
                if case .elapsed(let ms) = results[host + "/" + id] { longest = max(longest, ms) }
            }
        }
        return longest
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: "gauge.with.dots.needle.50percent")
                VStack(alignment: .leading, spacing: 4) {
                    Text("线路对比").font(.system(size: 15, weight: .bold))
                    Text("HTTPS 响应时间  ·  \(targets.count) 个目标")
                        .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
                }
                Spacer()
                Menu {
                    Picker("对比线路", selection: $selection) {
                        Text("仅直连").tag("")
                        ForEach(choices) { line in Text(line.name).tag(line.id) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.left.arrow.right")
                        Text(selected.map { "直连与 " + $0.name } ?? "仅直连")
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 176)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14).frame(height: 34).background(XDialPalette.canvas, in: Capsule())
                }.menuStyle(.borderlessButton).menuIndicator(.visible)
                    .frame(maxWidth: 236, alignment: .trailing)
                    .disabled(busy).accessibilityLabel("对比线路").help(selected?.name ?? "仅直连")
                Button(action: toggle) {
                    Label(busy ? "停止测速" : "开始测速", systemImage: busy ? "stop.fill" : "play.fill")
                }.buttonStyle(LocalActionStyle(prominent: true)).disabled(!busy && targets.isEmpty)
            }.padding(.horizontal, 20).frame(height: 70).dashboardCard()
            if targets.isEmpty {
                DashboardEmpty(symbol: "magnifyingglass", title: "未找到匹配的测速目标", detail: "试试其他服务名或域名。")
                    .dashboardCard()
            } else {
                GeometryReader { geo in
                    let height = min(178, max(125, (geo.size.height - 14) / 2))
                    let peak = scale
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 14) {
                            ForEach(targets, id: \.1) { name, host in
                                target(name, host, peak).frame(maxWidth: .infinity).frame(height: height).dashboardCard()
                            }
                        }
                    }
                }
            }
            DashboardNote(text: "逐项发送不带账号信息的 HTTPS HEAD 请求，单次最多 5 秒。耗时包括建立连接与等待响应头，收到 HTTP 错误状态码也会计时。结果不代表模型可用性或生成速度。")
        }
    }

    private func target(_ name: String, _ host: String, _ peak: Int) -> some View {
        let icon = RouteGroup.icon(for: name)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 11) {
                DashboardIcon(symbol: icon.0, color: icon.1, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 15, weight: .bold))
                    Text(host).font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
                        .lineLimit(1).truncationMode(.middle).help(host).textSelection(.enabled)
                }
                Spacer()
                if results[host + "/direct"] == .measuring || results[host + "/" + selection] == .measuring {
                    ProgressView().controlSize(.small)
                } else if let selected, case .elapsed(let direct) = results[host + "/direct"],
                          case .elapsed(let proxy) = results[host + "/" + selection] {
                    let difference = abs(direct - proxy)
                    let name = direct <= proxy ? "直连" : selected.name
                    let comparison = difference == 0 ? "耗时相同" : "\(name) 快 \(difference) ms"
                    DashboardBadge(title: comparison, color: direct < proxy ? XDialPalette.download : XDialPalette.accent)
                        .frame(maxWidth: 134, alignment: .trailing).help(comparison)
                }
            }
            Spacer(minLength: 0)
            reading("直连", results[host + "/direct"], color: XDialPalette.download, peak: peak)
            if let selected {
                reading(selected.name, results[host + "/" + selected.id], color: XDialPalette.accent, peak: peak)
            }
        }.padding(.horizontal, 19).padding(.vertical, 15)
    }

    private func reading(_ name: String, _ reading: ProbeReading?, color: Color, peak: Int) -> some View {
        let label: String
        let ratio: CGFloat
        switch reading {
        case .elapsed(let ms):
            ratio = CGFloat(ms) / CGFloat(peak)
            label = "\(ms) ms"
        case .measuring: ratio = 0; label = "测速中"
        case .failed: ratio = 0; label = "失败"
        case nil: ratio = 0; label = "待测"
        }
        return HStack(spacing: 10) {
            Text(name).foregroundStyle(XDialPalette.textSecondary).lineLimit(1).truncationMode(.middle)
                .frame(width: 78, alignment: .leading).help(name)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(XDialPalette.canvas)
                    Capsule().fill(color).frame(width: geo.size.width * ratio)
                        .interactionMotion(LocalMotion.disclosure, value: ratio)
                }
            }.frame(height: 6)
            Text(label).fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(reading == .failed ? XDialPalette.danger :
                    (reading == nil ? XDialPalette.textSecondary : color))
                .frame(width: 72, alignment: .trailing)
        }.font(.system(size: 12)).accessibilityElement(children: .combine)
    }
}

struct DaylightLog: View {
    let rows: [ProviderConnectionEntry]
    let query: String
    let running: Bool
    let failed: Bool
    let ruleName: (ProviderConnectionEntry) -> String
    let lineName: (String) -> String
    let result: (ProviderConnectionEntry) -> String
    @State private var hovered: UInt64?

    var body: some View {
        let matches = rows.filter { query.isEmpty || $0.host.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 13) {
            HStack(spacing: 13) {
                DashboardIcon(symbol: "waveform.path.ecg.rectangle")
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近连接").font(.system(size: 15, weight: .bold))
                    Text(running && !failed ? "每秒刷新  ·  离开本页后清空" : "仅在本页打开时记录")
                        .font(.system(size: 11)).foregroundStyle(XDialPalette.textSecondary)
                }
                Spacer()
                if running && !failed {
                    count(query.isEmpty ? "全部" : "匹配", matches.count)
                    count("TCP", matches.filter { $0.network == "TCP" }.count)
                    count("UDP", matches.filter { $0.network == "UDP" }.count)
                }
                DashboardBadge(title: failed ? "读取失败" : running ? "记录中" : "未启动",
                               symbol: "circle.fill", color: failed ? XDialPalette.danger :
                                (running ? XDialPalette.success : XDialPalette.textSecondary))
            }.padding(.horizontal, 20).frame(height: 70).dashboardCard()
            VStack(spacing: 0) {
                if failed || !running {
                    DashboardEmpty(symbol: "network.slash", title: failed ? "无法读取当前连接" : "请先启动代理")
                } else if rows.isEmpty {
                    DashboardEmpty(symbol: "network", title: "等待新连接", detail: "有请求通过 XDial 时会在这里显示。")
                } else if matches.isEmpty {
                    DashboardEmpty(symbol: "magnifyingglass", title: "没有匹配的连接", detail: "试试其他域名或 IP。")
                } else {
                    HStack(spacing: 12) {
                        Text("时间").frame(width: 68, alignment: .leading)
                        Text("目标").frame(maxWidth: .infinity, alignment: .leading)
                        Text("规则").frame(width: 90, alignment: .leading)
                        Text("出口").frame(width: 112, alignment: .leading)
                        Text("建连").frame(width: 104, alignment: .trailing)
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
                        .frame(height: 39).padding(.horizontal, 20)
                    LocalDivider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(matches) { row in entry(row) }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).dashboardCard()
            DashboardNote(text: "保留最近 40 条记录。规则编号来自 sing-box。TCP 显示建连耗时，UDP 仅显示路由。线路组显示路由时选中的成员。")
        }
    }

    private func count(_ name: String, _ value: Int) -> some View {
        HStack(spacing: 6) {
            Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            Text("\(value)").font(.system(size: 16, weight: .bold, design: .rounded)).monospacedDigit()
        }.padding(.trailing, 8)
    }

    private func entry(_ row: ProviderConnectionEntry) -> some View {
        let routed = row.result == "routed"
        let success = row.result == "connected" || (routed && row.network == "UDP")
        let color = success ? XDialPalette.success : routed ? XDialPalette.progress : XDialPalette.danger
        let outbound = lineName(row.outbound)
        return HStack(spacing: 12) {
            Text(Date(timeIntervalSince1970: Double(row.at) / 1000), format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                .monospacedDigit().frame(width: 68, alignment: .leading).foregroundStyle(XDialPalette.textSecondary)
            HStack(spacing: 8) {
                Text(row.network).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(row.network == "UDP" ? XDialPalette.duration : XDialPalette.download)
                Text(row.host).fontWeight(.medium).truncationMode(.middle).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading).help("\(row.network) · \(row.host) · \(row.port)")
            Text(ruleName(row)).frame(width: 90, alignment: .leading).foregroundStyle(XDialPalette.textSecondary)
            DashboardBadge(title: outbound, color: row.outbound == "direct" ? XDialPalette.textSecondary : XDialPalette.accent)
                .frame(width: 112, alignment: .leading).help(outbound)
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(result(row)).monospacedDigit().foregroundStyle(success ? XDialPalette.textPrimary : color)
            }.frame(width: 104, alignment: .trailing)
        }
        .font(.system(size: 12)).lineLimit(1).frame(height: 41).padding(.horizontal, 20)
        .background(hovered == row.id ? XDialPalette.selection.opacity(0.06) : Color.clear)
        .overlay(alignment: .bottom) { LocalDivider().opacity(0.5).padding(.horizontal, 20) }
        .interactionMotion(LocalMotion.hover, value: hovered == row.id)
        .onHover { inside in
            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
        .contextMenu {
            Button("复制目标") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.host, forType: .string)
            }
        }
    }
}

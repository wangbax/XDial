import SwiftUI

struct MobileConnectionEntry: Decodable, Identifiable {
    let id: UInt64
    let at: Int64
    let host, network, outbound, result: String
    let port, rule, milliseconds: Int

    func route(in profile: Profile, chinese: Bool) -> String {
        if outbound == "direct" { return chinese ? "直连" : "Direct" }
        if outbound == "vpn" { return "AnyConnect" }
        for prefix in ["proxy-", "tailscale-"] where outbound.hasPrefix(prefix) {
            let id = String(outbound.dropFirst(prefix.count))
            if let line = profile.lines.first(where: { $0.id == id }) { return line.name }
        }
        return outbound
    }
}

struct MobileConnectionView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var entries: [MobileConnectionEntry] = []
    @State private var unavailable = false
    private var watching: Bool { app.isConnected && phase == .active }
    private var matches: [MobileConnectionEntry] {
        entries.filter { query.isEmpty || $0.host.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                if !watching || unavailable || matches.isEmpty {
                    Text(message).foregroundStyle(.secondary)
                } else {
                    ForEach(matches) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.host).font(.subheadline.weight(.medium))
                                    .lineLimit(2).textSelection(.enabled)
                                Spacer()
                                Text(Date(timeIntervalSince1970: Double(entry.at) / 1000), style: .time)
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                            Label(entry.route(in: app.profile, chinese: app.language == .zh),
                                  systemImage: "arrow.turn.down.right")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(XDialTheme.accent)
                            HStack {
                                Text("\(entry.network) · \(entry.port)")
                                if entry.rule > 0 { Text("#\(entry.rule)") }
                                if entry.rule == 0 { Text(app.tr("默认", "Default")) }
                                Spacer()
                                Text(result(entry))
                                    .foregroundStyle(["connected", "routed"].contains(entry.result)
                                                     ? XDialTheme.inkSecondary : XDialTheme.danger)
                            }
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(app.tr("仅查看时保留最近 40 条新连接，离开后清空。TCP 显示建连用时，UDP 仅显示路由。编号为内核规则序号。",
                            "Only the latest 40 new connections are held in memory while viewing. TCP shows dial time, UDP shows routing only. Numbers refer to compiled rules."))
            }
        }
        .xdialGroupedBackground()
        .navigationTitle(app.tr("实时连接日志", "Live connections"))
        .searchable(text: $query, prompt: app.tr("域名或 IP", "Domain or IP"))
        .task(id: watching) {
            entries = []
            unavailable = false
            guard watching else { return }
            let session = UUID()
            while !Task.isCancelled {
                let raw = await app.liveConnections(session: session, enabled: true)
                guard !Task.isCancelled else { break }
                let snapshot = raw.flatMap { try? JSONDecoder().decode([MobileConnectionEntry].self, from: Data($0.utf8)) }
                entries = snapshot ?? []
                unavailable = snapshot == nil
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
            _ = await app.liveConnections(session: session, enabled: false)
        }
    }

    private var message: String {
        if !app.isConnected { return app.tr("连接后可查看实际出口。", "Connect to see live routes.") }
        if unavailable { return app.tr("当前隧道暂时无法提供日志。", "The tunnel cannot provide a log right now.") }
        return query.isEmpty ? app.tr("等待新连接…", "Waiting for connections…") : app.tr("无匹配连接", "No matching connections")
    }

    private func result(_ entry: MobileConnectionEntry) -> String {
        switch entry.result {
        case "connected": return "\(entry.milliseconds) ms"
        case "routed": return entry.network == "UDP" ? app.tr("已分流", "Routed") : "…"
        case "timeout": return app.tr("超时", "Timeout")
        case "refused": return app.tr("拒绝", "Refused")
        case "dns": return app.tr("解析失败", "DNS error")
        case "unreachable": return app.tr("不可达", "Unreachable")
        case "cancelled": return app.tr("已取消", "Cancelled")
        default: return app.tr("失败", "Failed")
        }
    }
}

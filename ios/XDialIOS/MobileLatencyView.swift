import Libbox
import SwiftUI

struct MobileLatencyView: View {
    @EnvironmentObject private var app: AppState
    @State private var selection = ""
    @State private var readings: [String: String] = [:]
    @State private var running = false
    private let targets = [
        ("OpenAI", "api.openai.com"), ("ChatGPT", "chatgpt.com"),
        ("Gemini", "generativelanguage.googleapis.com"), ("Claude", "api.anthropic.com")
    ]
    private var choices: [Line] {
        app.profile.lines.filter {
            ["socks", "trojan", "shadowsocks", "vmess", "anytls"].contains($0.type) && app.isUsableRouteLine($0)
        }
    }

    var body: some View {
        Form {
            Section {
                Picker(app.tr("对比线路", "Compare with"), selection: $selection) {
                    Text(app.tr("仅直连", "Direct only")).tag("")
                    ForEach(choices) { Text($0.name).tag($0.id) }
                }
                .disabled(running)
                .onChange(of: selection) { readings.removeAll() }
                Button(running ? app.tr("停止测速", "Stop") : app.tr("开始测速", "Start test")) {
                    if !running { readings.removeAll() }
                    running.toggle()
                }
                .disabled(!app.canMutateConfiguration || !app.dataUseNoticeAccepted)
            } footer: {
                Text(app.tr("断开后可测试下方四个地址的 HTTPS 延迟。测试不发送账号或对话，也不反映模型生成速度。",
                            "Disconnect to check HTTPS latency to the four hosts below. No account or chat data is sent. This does not measure model speed."))
            }
            ForEach(targets, id: \.1) { title, host in
                Section {
                    LabeledContent(app.tr("直连", "Direct"), value: readings[host] ?? "—")
                    if let line = choices.first(where: { $0.id == selection }) {
                        LabeledContent(line.name, value: readings[host + "/proxy"] ?? "—")
                    }
                } header: {
                    Text("\(title) · \(host)").textCase(nil)
                }
                .monospacedDigit()
            }
        }
        .navigationTitle(app.tr("AI 测速", "AI latency"))
        .xdialGroupedBackground()
        .onChange(of: app.hasActiveTunnel) { running = false }
        .task(id: running) {
            guard running else { return }
            let paths = [Line(id: "direct", name: "Direct", type: "direct")] + choices.filter { $0.id == selection }
            for (_, host) in targets {
                for line in paths {
                    guard !Task.isCancelled, app.canMutateConfiguration else { return }
                    let key = host + (line.type == "direct" ? "" : "/proxy")
                    readings[key] = "…"
                    let ms = await Task.detached(priority: .userInitiated) { Self.measure(line, host: host) }.value
                    guard !Task.isCancelled else { return }
                    readings[key] = ms.map { "\($0) ms" } ?? app.tr("未连通", "Failed")
                }
            }
            running = false
        }
    }

    private nonisolated static func measure(_ line: Line, host: String) -> Int? {
        struct Result: Decodable { let milliseconds: Int? }
        guard let data = try? JSONEncoder().encode(line) else { return nil }
        var error: NSError?
        let raw = LibboxProbeStandaloneLineLatencyAtURL(String(decoding: data, as: UTF8.self),
                                                        "https://\(host)/", 5000, &error)
        guard error == nil else { return nil }
        return try? JSONDecoder().decode(Result.self, from: Data(raw.utf8)).milliseconds
    }
}

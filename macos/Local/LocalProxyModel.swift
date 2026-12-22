import AppKit
import Libbox
import SwiftUI

@MainActor
final class LocalProxyModel: ObservableObject, LineDiagnosticsSource {
    @Published private(set) var profile = Profile()
    @Published private(set) var nodes: [Line] = []
    @Published private(set) var selectedID = ""
    @Published private(set) var source = ""
    @Published private(set) var diagnosticTransaction: String?
    @Published var message: String?
    @Published var portText = UserDefaults.standard.string(forKey: "listenPort") ?? "5181"

    private var engine: LibboxLibbox?
    var running: Bool { diagnosticTransaction != nil }
    var address: String { "127.0.0.1:\(portText)" }
    var diagnosticLines: [Line] { profile.lines }
    var scene: Scenario? { profile.scenarios.first }
    var upstream: Line? { profile.lines.first { $0.type == "socks" } }
    var stateChanged: (() -> Void)?

    func readV2Ray() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for root in [".local/share", "Library/Application Support", ".config"] {
            let url = home.appendingPathComponent(root + "/v2rayN/binConfigs/config.json")
            if FileManager.default.fileExists(atPath: url.path) {
                load(url, source: "v2rayN")
                return
            }
        }
        message = "未找到 v2rayN 的运行配置。可导入文件或手动添加 SOCKS5。"
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.prompt = "导入"
        panel.message = "选择 Xray 配置文件或包含 SOCKS5 链接的文本文件。只读取线路，不导入路由。"
        if panel.runModal() == .OK, let url = panel.url { load(url, source: "本地文件") }
    }

    private func load(_ url: URL, source: String) {
        guard !running else { return }
        guard let input = try? String(contentsOf: url, encoding: .utf8) else {
            message = "无法读取配置文件，请检查文件和读取权限。"
            return
        }
        var error: NSError?
        let raw = LibboxImportProfile(input, "auto", "local", true, &error)
        guard error == nil, let imported = try? JSONDecoder().decode(Profile.self, from: Data(raw.utf8)),
              install(imported.lines.filter { $0.type == "socks" && $0.enabled }, source: source) else {
            message = "没有可用的 SOCKS5 线路，请检查文件或手动添加。"
            return
        }
    }

    @discardableResult
    func install(_ choices: [Line], source: String) -> Bool {
        guard !running, let line = choices.first, select(line) else { return false }
        nodes = choices
        self.source = source
        return true
    }

    @discardableResult
    func select(_ line: Line) -> Bool {
        guard !running, let data = try? JSONEncoder().encode(line) else { return false }
        var error: NSError?
        let raw = LibboxLocalProxyProfile(String(decoding: data, as: UTF8.self), &error)
        guard error == nil, var candidate = try? JSONDecoder().decode(Profile.self, from: Data(raw.utf8)),
              candidate.scenarios.count == 1 else { return false }
        let defaults = UserDefaults.standard
        for index in candidate.scenarios[0].bindings.indices {
            let key = candidate.scenarios[0].bindings[index].ruleSetID
            if let saved = defaults.string(forKey: key), saved == "direct" || saved == "local" {
                candidate.scenarios[0].bindings[index].lineID = saved
            }
        }
        if let saved = defaults.string(forKey: "fallback"), saved == "direct" || saved == "local" {
            candidate.scenarios[0].defaultLineID = saved
        }
        selectedID = line.id
        profile = candidate
        message = nil
        return true
    }

    func route(_ index: Int?) -> Binding<String> {
        Binding {
            guard let scene = self.scene else { return "direct" }
            if let index, scene.bindings.indices.contains(index) { return scene.bindings[index].lineID }
            return scene.defaultLineID
        } set: { value in
            guard !self.running, let scene = self.scene else { return }
            let key: String
            if let index, scene.bindings.indices.contains(index) {
                key = scene.bindings[index].ruleSetID
                self.profile.scenarios[0].bindings[index].lineID = value
            } else {
                key = "fallback"
                self.profile.scenarios[0].defaultLineID = value
            }
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    func start() {
        guard !running, let line = upstream else { return }
        guard let port = Int(portText), (1024...65535).contains(port) else {
            message = "本地端口应在 1024 到 65535 之间。"
            return
        }
        if port == line.socksPort && ["localhost", "127.0.0.1", "::1"].contains(line.socksServer.lowercased()) {
            message = "上游不能指向本地监听端口。"
            return
        }
        guard let data = try? JSONEncoder().encode(profile) else {
            message = "无法读取当前分流设置。"
            return
        }
        var error: NSError?
        guard let started = LibboxStartLocalProxy(String(decoding: data, as: UTF8.self), port, &error) else {
            message = "无法启动，请检查端口是否被占用，或重新选择上游。"
            return
        }
        engine = started
        diagnosticTransaction = UUID().uuidString
        portText = String(port)
        UserDefaults.standard.set(portText, forKey: "listenPort")
        message = nil
        stateChanged?()
    }

    func stop() {
        guard let engine else { return }
        do {
            try engine.stop()
            message = nil
        } catch {
            message = "停止时遇到错误，请退出并重新打开。"
        }
        self.engine = nil
        diagnosticTransaction = nil
        stateChanged?()
    }

    func copyAddress(_ scheme: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(scheme)://\(address)", forType: .string)
    }

    func tr(_ zh: String, _ en: String) -> String { zh }
    func allowDiagnosticsProbe() -> Bool { true }
    func diagnosticLineName(_ id: String) -> String? { profile.lines.first { $0.id == id }?.name }
    func diagnosticRuleName(_ entry: ProviderConnectionEntry) -> String? {
        guard let bindings = scene?.bindings, bindings.indices.contains(entry.rule - 1) else { return nil }
        return profile.ruleSets.first { $0.id == bindings[entry.rule - 1].ruleSetID }?.name
    }

    func diagnosticConnections(transactionID: String, enabled: Bool) async throws -> [ProviderConnectionEntry] {
        guard let engine, diagnosticTransaction == transactionID else { return [] }
        let raw = engine.connectionLog(transactionID, enabled: enabled)
        return try JSONDecoder().decode([ProviderConnectionEntry].self, from: Data(raw.utf8))
    }
}

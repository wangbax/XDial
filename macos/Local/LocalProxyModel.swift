import AppKit
import Libbox
import SwiftUI
import SystemConfiguration

enum AccessMode: String {
    case ai = "AI 分流"
    case myIP = "MyIP 代理"
    case company = "公司网络"
}

struct CompanyScenario: Decodable, Identifiable {
    let id, name: String
    let vpn, preferred: Bool
    let rules: Int
}

@MainActor
final class LocalProxyModel: ObservableObject, LineDiagnosticsSource {
    @Published private(set) var profile = Profile()
    @Published private(set) var nodes: [Line] = []
    @Published private(set) var selectedID = ""
    @Published private(set) var source = ""
    @Published private(set) var diagnosticTransaction: String?
    @Published var message: String?
    @Published var portText = UserDefaults.standard.string(forKey: "listenPort") ?? "5181"

    @Published var useTUN = false
    private var tunnel: LibboxLocalTunnel?
    @Published var mode: AccessMode = .ai
    @Published var includeAI = true
    @Published private(set) var scenarios: [CompanyScenario] = []
    @Published var scenarioID = ""
    @Published var showVPNLogin = false
    @Published private(set) var connecting = false
    @Published private(set) var vpnReady = false

    @Published private(set) var linkedServices = Set(UserDefaults.standard.stringArray(forKey: "linkedProxyServices") ?? [])
    @Published private(set) var systemProxyActive = false
    @Published private(set) var applyingProxy = false
    private var ownedServices = Set<String>()
    var linked: Bool { !linkedServices.isEmpty }
    var proxySummary: String {
        if useTUN {
            if let tunnel { return "TUN · \(tunnel.interfaceName()) · 临时路由和 DNS 已启用" }
            return connecting ? "请在 macOS 中授权，随后会检查网卡收发、外网和 DNS。" : "需要管理员授权。网络检查失败时自动撤销接管。"
        }
        if applyingProxy { return "正在更新系统代理…" }
        if running && systemProxyActive {
            return linked ? "系统代理已接入，停止或正常退出时自动关闭。" : "系统代理已指向此端口，尚未启用启停联动。"
        }
        if linked && !running { return "启动后接入系统代理，停止时自动关闭。" }
        return "仅处理发往本机端口的请求。"
    }

    private(set) var startedAt: Date?

    func trafficSnapshot() -> ProviderTrafficSnapshot? {
        guard let engine else { return nil }
        return try? JSONDecoder().decode(ProviderTrafficSnapshot.self, from: Data(engine.trafficTotals().utf8))
    }

    private var monitor: Task<Void, Never>?
    private var engine: LibboxLibbox?
    private var companyPath: String { Bundle.main.resourceURL?.appendingPathComponent("Company").path ?? "" }
    var currentScenario: CompanyScenario? { scenarios.first { $0.id == scenarioID } }
    var usesAI: Bool { mode == .ai || (mode == .company && includeAI) }
    var needsUpstream: Bool { mode == .myIP || usesAI }
    var requiresVPN: Bool { mode == .company && currentScenario?.vpn == true }
    var locked: Bool { running || connecting || applyingProxy }
    var canStart: Bool {
        !locked && (!needsUpstream || upstream != nil) && (mode != .company || currentScenario != nil)
    }
    var actionTitle: String {
        if connecting { return "正在连接…" }
        if useTUN { return running ? "停止 TUN" : (requiresVPN ? "连接 VPN 和 TUN" : "启动 TUN") }
        if running { return requiresVPN ? "断开 VPN" : "停止代理" }
        return requiresVPN ? "连接公司 VPN" : "启动代理"
    }
    var statusTitle: String {
        if connecting { return "连接中" }
        guard running else { return "未启动" }
        if requiresVPN { return vpnReady ? "公司 VPN 已连接" : "VPN 暂不可用" }
        return "\(mode.rawValue)运行中"
    }
    var running: Bool { diagnosticTransaction != nil }
    var address: String { "127.0.0.1:\(portText)" }
    var diagnosticLines: [Line] { profile.lines }
    var scene: Scenario? { profile.scenarios.first }
    var upstream: Line? { profile.lines.first { $0.type == "socks" } }
    var stateChanged: (() -> Void)?

    func loadCompany() {
        guard !locked, FileManager.default.fileExists(atPath: companyPath) else { return }
        var error: NSError?
        let raw = LibboxCompanyScenarios(companyPath, &error)
        guard error == nil,
              let choices = try? JSONDecoder().decode([CompanyScenario].self, from: Data(raw.utf8)),
              !choices.isEmpty else {
            message = "公司场景或离线规则不可用，请检查安装包。"
            return
        }
        scenarios = choices
        scenarioID = (choices.first { $0.preferred && $0.vpn } ?? choices.first { $0.vpn } ?? choices[0]).id
        includeAI = upstream != nil
    }

    private func systemDNS() -> String? {
        guard let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any],
              let servers = state[kSCPropNetDNSServerAddresses as String] as? [String], !servers.isEmpty,
              let data = try? JSONEncoder().encode(servers) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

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
        guard !locked else { return }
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
        guard !locked, let line = choices.first, select(line) else { return false }
        nodes = choices
        self.source = source
        return true
    }

    @discardableResult
    func select(_ line: Line) -> Bool {
        guard !locked, let data = try? JSONEncoder().encode(line) else { return false }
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
        if let index = candidate.lines.firstIndex(where: { $0.id == "local" }) {
            candidate.lines[index].name = "MyIP"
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
            guard !self.locked, let scene = self.scene else { return }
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
        guard canStart else { return }
        if requiresVPN { showVPNLogin = true } else { connect() }
    }

    func connect(username: String = "", password: String = "") {
        guard canStart else { return }
        showVPNLogin = false
        guard let port = Int(portText), (1024...65535).contains(port) else {
            message = "本地端口应在 1024 到 65535 之间。"
            return
        }
        if needsUpstream, let line = upstream, port == line.socksPort,
           ["localhost", "127.0.0.1", "::1"].contains(line.socksServer.lowercased()) {
            message = "上游不能指向本地监听端口。"
            return
        }
        let mode = mode, path = companyPath, scene = scenarioID, vpn = requiresVPN
        let useTUN = useTUN
        let dns = mode == .company || useTUN ? systemDNS() : ""
        guard let dns else {
            message = "未获取到系统 DNS，请检查网络后重试。"
            return
        }
        let profileJSON: String
        if needsUpstream {
            guard let data = try? JSONEncoder().encode(profile) else {
                message = "无法读取当前分流设置。"
                return
            }
            profileJSON = String(decoding: data, as: UTF8.self)
        } else {
            profileJSON = ""
        }
        message = nil
        connecting = true
        stateChanged?()
        Task { [self] in
            let (started, session, failure) = await Task.detached(priority: .userInitiated) {
                () -> (LibboxLibbox?, LibboxLocalTunnel?, String?) in
                var error: NSError?
                if useTUN {
                    let session = LibboxStartLocalTUN(mode == .company ? path : "", scene, dns,
                                                       profileJSON, username, password, port, mode == .myIP, &error)
                    return (session?.engine(), session, error?.localizedDescription)
                }
                let box: LibboxLibbox?
                switch mode {
                case .ai: box = LibboxStartLocalProxy(profileJSON, port, &error)
                case .myIP: box = LibboxStartMyIPProxy(profileJSON, port, &error)
                case .company:
                    box = LibboxStartCompanyProxy(path, scene, dns, profileJSON, username, password, port, &error)
                }
                return (box, nil, nil)
            }.value
            connecting = false
            defer { stateChanged?() }
            guard let started else {
                if useTUN { message = failure ?? "TUN 启动失败，请检查授权与网络设置。"; return }
                message = vpn ? "公司 VPN 连接失败，请检查账号、网络和本机端口。" : "启动失败，请检查端口、线路和场景设置。"
                return
            }
            tunnel = session
            engine = started
            vpnReady = vpn && started.companyVPNReady()
            startedAt = Date()
            diagnosticTransaction = UUID().uuidString
            portText = String(port)
            UserDefaults.standard.set(portText, forKey: "listenPort")
            if linked && !useTUN { setProxyLink(true) }
            systemProxyActive = LocalSystemProxy.active(port: port)
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self, let engine = self.engine else { return }
                    if !engine.isRunning() || self.tunnel?.healthy() == false {
                        self.stop()
                        self.message = self.useTUN ? "TUN 连接或 DNS 检查失败，已停止接管。可切回系统代理。" : "连接已中断，请重新启动。"
                        return
                    }
                    if vpn { self.vpnReady = engine.companyVPNReady() }
                    let active = LocalSystemProxy.active(port: port)
                    if active != self.systemProxyActive { self.systemProxyActive = active }
                }
            }
        }
    }

    func setProxyLink(_ enable: Bool) {
        guard !useTUN, !applyingProxy, let port = Int(portText), running || !enable else { return }
        if enable {
            guard applyProxy(true, port: port) else { return }
            if !linked { linkedServices = ownedServices }
        } else {
            guard applyProxy(false, port: port) else { return }
            linkedServices = []
        }
        UserDefaults.standard.set(Array(linkedServices), forKey: "linkedProxyServices")
        message = nil
    }

    private func applyProxy(_ enable: Bool, port: Int) -> Bool {
        if !enable && ownedServices.isEmpty { return true }
        applyingProxy = true
        defer {
            systemProxyActive = LocalSystemProxy.active(port: port)
            applyingProxy = false
        }
        do {
            let scope = enable ? (linked ? linkedServices : nil) : ownedServices
            let services = try LocalSystemProxy.setEnabled(enable, port: port, services: scope)
            if enable && services.isEmpty {
                message = "没有匹配的网络服务。请先将 HTTP、HTTPS 和 SOCKS 代理都设为本机地址。"
                return false
            }
            ownedServices = services
            return true
        } catch {
            message = enable ? "未能启用系统代理，请检查网络设置。本机端口仍可使用。"
                             : "未能关闭系统代理，已保留本机监听。请检查网络设置后重试。"
            return false
        }
    }

    func stop() {
        guard !applyingProxy, let engine, let port = Int(portText), applyProxy(false, port: port) else { return }
        systemProxyActive = false
        monitor?.cancel()
        monitor = nil
        vpnReady = false
        do {
            if let tunnel { try tunnel.stop() } else { try engine.stop() }
            message = nil
        } catch {
            message = "停止时遇到错误，请退出并重新打开。"
        }
        self.tunnel = nil
        self.engine = nil
        startedAt = nil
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
        guard !useTUN, usesAI, let bindings = scene?.bindings, bindings.indices.contains(entry.rule - 1) else { return nil }
        return profile.ruleSets.first { $0.id == bindings[entry.rule - 1].ruleSetID }?.name
    }

    func diagnosticConnections(transactionID: String, enabled: Bool) async throws -> [ProviderConnectionEntry] {
        guard let engine, diagnosticTransaction == transactionID else { return [] }
        let raw = engine.connectionLog(transactionID, enabled: enabled)
        return try JSONDecoder().decode([ProviderConnectionEntry].self, from: Data(raw.utf8))
    }
}

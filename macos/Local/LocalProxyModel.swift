import AppKit
import Combine
import Libbox
import SwiftUI

enum AccessMode: String {
    case automatic = "自动场景"
    case ai = "AI 分流"
    case globalProxy = "全局代理"
    case company = "公司网络"

    init?(savedValue: String) {
        // Existing installations persisted the old mode title, not a line name.
        self.init(rawValue: savedValue == "MyIP 代理" ? Self.globalProxy.rawValue : savedValue)
    }
}

@MainActor
final class LocalProxyModel: ObservableObject, LineDiagnosticsSource {
    @Published private(set) var profile = Profile()
    @Published private(set) var nodes: [Line] = []
    @Published private(set) var selectedID = ""
    @Published private(set) var plan = LocalPlan()
    @Published private(set) var configurationReady = false
    private var workspace: LibboxLocalWorkspace?
    private let configurationStore = LocalConfigurationStore()
    @Published private(set) var diagnosticTransaction: String?
    @Published var message: String?
    @Published var portText = UserDefaults.standard.string(forKey: "listenPort") ?? "5181"

    @Published var useTUN = UserDefaults.standard.bool(forKey: "lastUsedTUN")
    private var tunnel: LibboxLocalTunnel?
    @Published var mode: AccessMode = .ai {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "accessMode")
            if mode == .company, let saved = UserDefaults.standard.string(forKey: "manualScenarioID"),
               scenarios.contains(where: { $0.id == saved }) { scenarioID = saved }
            configureAutomaticSelection()
        }
    }
    @Published private(set) var selection: LocalSelection?
    @Published private(set) var surveyStatus = ""
    @Published private(set) var wifiAccess: WiFiSSIDAccessState = .checking
    @Published private(set) var pendingLogin: LocalSelection?
    private var credentials: (vpnID: String, user: String, password: String)?
    private var survey: Task<Void, Never>?
    private var surveyDue = Date.distantPast
    private var lastNetwork: LocalNetwork?
    private var switchGuard = ScenarioAutoSwitchGuard()
    @Published private var ssid: String?
    @Published private var officeKeys = Set(UserDefaults.standard.stringArray(forKey: "officeWiFiKeys") ?? [])
    private lazy var wifi = WiFiSSIDMonitor(onSettling: { [weak self] in
        self?.surveyDue = Date().addingTimeInterval(2)
    }, onUpdate: { [weak self] ssid, access, _, _ in
        self?.wifiAccess = access
        self?.ssid = ssid
        self?.surveyDue = .distantPast
    })
    var loginRequested: (() -> Void)?
    @Published var includeAI = true
    @Published private(set) var scenarios: [CompanyScenario] = []
    @Published var scenarioID = ""
    @Published var showVPNLogin = false
    @Published private(set) var vpnReady = false

    @Published private(set) var linkedServices = Set(UserDefaults.standard.stringArray(forKey: "linkedProxyServices") ?? [])
    @Published private(set) var systemProxyActive = false
    private enum Operation { case connecting, linking, stopping, configuring }
    @Published private var operation: Operation?
    private var operationTask: Task<Void, Never>?
    @Published private var quitting = false
    var configuring: Bool { operation == .configuring }
    var connecting: Bool { operation == .connecting }
    var applyingProxy: Bool { operation == .linking }
    var stopping: Bool { operation == .stopping }
    var busy: Bool { operation != nil || quitting }
    var canToggle: Bool { !busy && (running || canStart) }

    // Claim the operation before yielding, including clicks from the menu bar.
    private func perform(_ kind: Operation, _ work: @escaping @MainActor () async -> Void) {
        guard operation == nil else { return }
        operation = kind
        operationTask = Task {
            await work()
            operation = nil
            operationTask = nil
            stateChanged?()
        }
        stateChanged?()
    }

    typealias ProxyChange = @Sendable (Bool, Int, Set<String>?) throws -> Set<String>
    private let changeProxy: ProxyChange
    init(usage: UsageHistory? = nil, changeProxy: @escaping ProxyChange = {
        try LocalSystemProxy.setEnabled($0, port: $1, services: $2)
    }) {
        self.usage = usage ?? UsageHistory()
        self.changeProxy = changeProxy
    }
    private var ownedServices = Set<String>()
    var linked: Bool { !linkedServices.isEmpty }
    var proxySummary: String {
        if stopping { return useTUN ? "正在释放虚拟网卡和临时网络设置…" : "正在断开代理…" }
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
    let usage: UsageHistory
    private var usageClearedDuringShutdown = false

    func collectUsage() {
        if let engine { usage.collect(engine.drainLocalUsage()) }
    }

    func clearUsage() {
        // Discard the unflushed interval too. Subsequent bytes from ongoing
        // connections still belong to the new history.
        if stopping && engine == nil { usageClearedDuringShutdown = true }
        _ = engine?.drainLocalUsage()
        usage.clear()
    }

    // The menu and dashboard share one session baseline even when the window
    // is closed. The one-second samples never drain the usage database.
    let liveTraffic = CurrentValueSubject<LocalTraffic, Never>(LocalTraffic())
    @Published var dashboardRequest: LocalDestination?

    private func sampleTraffic() {
        guard let engine,
              let totals = try? JSONDecoder().decode(ProviderTrafficSnapshot.self, from: Data(engine.trafficTotals().utf8))
        else { return }
        var next = liveTraffic.value
        next.sample(totals, at: ProcessInfo.processInfo.systemUptime,
                    directBytes: engine.localDirectBytes(), region: selection?.region ?? "")
        liveTraffic.send(next)
    }

    private var monitor: Task<Void, Never>?
    private var engine: LibboxLibbox?
    private var companyPath: String { Bundle.main.resourceURL?.appendingPathComponent("Company").path ?? "" }
    var currentScenario: CompanyScenario? { scenarios.first { $0.id == scenarioID } }
    var usesAI: Bool { mode == .ai || (mode == .company && includeAI) }
    var needsUpstream: Bool { mode == .globalProxy || usesAI || (mode == .automatic && selection?.usesProxyOverride == true) }
    var requiresVPN: Bool { (mode == .company || mode == .automatic) && currentScenario?.vpn == true }
    var locked: Bool { running || busy }
    var canStart: Bool {
        !locked && (!needsUpstream || upstream != nil) && (mode != .company || currentScenario != nil)
            && (mode != .automatic || selection != nil)
    }
    var actionTitle: String {
        if configuring { return "更新配置…" }
        if stopping { return "正在停止…" }
        if applyingProxy { return "正在更新代理…" }
        if connecting { return "正在连接…" }
        if mode == .automatic && !running && selection == nil { return "等待识别网络" }
        if useTUN { return running ? "停止 TUN" : (requiresVPN ? "连接 VPN 和 TUN" : "启动 TUN") }
        if running { return requiresVPN ? "断开 VPN" : "停止代理" }
        return requiresVPN ? "连接公司 VPN" : "启动代理"
    }
    var statusTitle: String {
        if configuring { return "配置中" }
        if stopping { return "停止中" }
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

    func loadConfiguration() {
        configure(nil)
    }

    func save(_ change: LocalPlan, selected: String? = nil, completion: (() -> Void)? = nil) {
        guard configurationReady else { return }
        configure(change, selected: selected, completion: completion)
    }

    private func configure(_ change: LocalPlan?, selected: String? = nil, completion: (() -> Void)? = nil) {
        guard !locked else { return }
        let directory = FileManager.default.fileExists(atPath: companyPath) ? companyPath : ""
        let previous = plan, store = configurationStore
        message = nil
        perform(.configuring) { [self] in
            do {
                let (next, runtime, choices) = try await Task.detached(priority: .userInitiated) {
                    var next: LocalPlan
                    if let change { next = change }
                    else { next = try store.load(template: LocalPlan.template(directory)) }
                    let runtime = try next.compile(directory)
                    let choices = try next.resolveScenes(runtime)
                    if change != nil { try store.save(next, replacing: previous) }
                    return (next, runtime, choices)
                }.value
                let defaults = UserDefaults.standard
                let id = selected ?? defaults.string(forKey: "selectedLocalLine")
                let oldMode = mode
                plan = next
                workspace = runtime
                configurationReady = true
                scenarios = choices
                nodes = next.socks
                if let line = nodes.first(where: { $0.id == id }) ?? nodes.first {
                    _ = applyLine(line)
                } else {
                    profile = Profile()
                    selectedID = ""
                    defaults.removeObject(forKey:"selectedLocalLine")
                }
                includeAI = !nodes.isEmpty && (defaults.object(forKey: "companyIncludeAI") as? Bool ?? true)
                let manual = defaults.string(forKey: "manualScenarioID")
                scenarioID = choices.first(where: { $0.id == manual })?.id ?? next.preferred
                if change == nil {
                    mode = defaults.string(forKey: "accessMode").flatMap(AccessMode.init(savedValue:))
                        ?? (directory.isEmpty ? .ai : .automatic)
                }
                if mode == .automatic && oldMode == .automatic { configureAutomaticSelection() }
                completion?()
            } catch {
                message = (error as? ConfigurationError ?? .invalid).localizedDescription
            }
        }
    }

    func chooseScenario(_ id: String) {
        guard !locked, scenarios.contains(where: { $0.id == id }) else { return }
        scenarioID = id
        UserDefaults.standard.set(id, forKey: "manualScenarioID")
    }

    func chooseFile() {
        guard !locked, configurationReady else { return }
        let panel = NSOpenPanel()
        panel.prompt = "导入"
        panel.message = "仅导入 SOCKS5 线路。认证信息存入钥匙串，保留现有线路和场景。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), data.count <= 8 << 20,
              let input = String(data: data, encoding: .utf8) else {
            message = "文件无法读取或超过 8 MB。"
            return
        }
        var error: NSError?
        let raw = LibboxImportProfile(input, "auto", "local", true, &error)
        guard error == nil, let imported = try? JSONDecoder().decode(Profile.self, from: Data(raw.utf8)) else {
            message = "文件中没有可用的 SOCKS5 线路。"
            return
        }
        var next = plan
        let candidates = imported.lines.filter { $0.type == "socks" && $0.enabled }
        guard !candidates.isEmpty else { message = "文件中没有可用的 SOCKS5 线路。"; return }
        for line in candidates {
            if next.socks.contains(where: { $0.socksServer == line.socksServer && $0.socksPort == line.socksPort &&
                $0.socksUsername == line.socksUsername && $0.socksPassword == line.socksPassword }) { continue }
            let name = next.importedName(for: line)
            next.lines.append(Line(id: "managed-" + UUID().uuidString, name: name, type: "socks",
                                   socksServer: line.socksServer, socksPort: line.socksPort,
                                   socksUsername: line.socksUsername, socksPassword: line.socksPassword))
        }
        guard next.lines.count > plan.lines.count else { message = "这些线路已在 XDial 中。"; return }
        save(next)
    }

    @discardableResult
    func select(_ line: Line) -> Bool {
        guard !locked else { return false }
        return applyLine(line)
    }

    private func applyLine(_ line: Line) -> Bool {
        guard let data = try? JSONEncoder().encode(line) else { return false }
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
            candidate.lines[index].name = line.name
        }
        selectedID = line.id
        if configurationReady { defaults.set(line.id, forKey: "selectedLocalLine") }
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
        showVPNLogin = false
        guard !busy else { return }
        if mode == .automatic, running, let pendingLogin {
            guard pendingLogin.network == readNetwork() else { requestSurvey(); return }
            credentials = (loginScenario?.vpnID ?? "", username, password)
            self.pendingLogin = nil
            surveyStatus = "正在重新确认网络…"
            requestSurvey()
            return
        }
        guard canStart else { return }
        let automatic = mode == .automatic ? selection : nil
        if let automatic, automatic.network != readNetwork() {
            selection = nil
            requestSurvey()
            message = "网络有变化，正在重新识别。"
            return
        }
        guard let port = Int(portText), (1024...65535).contains(port) else {
            message = "本地端口应在 1024 到 65535 之间。"
            return
        }
        if needsUpstream, let line = upstream, port == line.socksPort,
           ["localhost", "127.0.0.1", "::1"].contains(line.socksServer.lowercased()) {
            message = "上游不能指向本地监听端口。"
            return
        }
        let mode = mode, runtime = workspace, scene = scenarioID, vpn = requiresVPN
        let useTUN = useTUN
        let dns = automatic?.network.dns ?? (mode == .company || useTUN ? LocalNetwork.systemDNS() : "")
        guard let dns else {
            message = "未获取到系统 DNS，请检查网络后重试。"
            return
        }
        let profileJSON: String
        if automatic != nil {
            profileJSON = needsUpstream ? automaticNode : ""
        } else if needsUpstream {
            guard let data = try? JSONEncoder().encode(profile) else {
                message = "无法读取当前分流设置。"
                return
            }
            profileJSON = String(decoding: data, as: UTF8.self)
        } else {
            profileJSON = ""
        }
        message = nil
        perform(.connecting) { [self] in
            let (started, session, failure) = await Task.detached(priority: .userInitiated) {
                () -> (LibboxLibbox?, LibboxLocalTunnel?, String?) in
                var error: NSError?
                if mode == .automatic || mode == .company {
                    guard let runtime else { return (nil, nil, "请先载入场景配置。") }
                    do {
                        if useTUN {
                            let session = try runtime.startTunnel(scene, dns: dns, region: automatic?.region ?? "",
                                overlay: profileJSON, username: username, password: password,
                                expected: automatic?.network.interface ?? "", port: port, office: automatic?.office ?? false)
                            return (session.engine(), session, nil)
                        }
                        let box = try runtime.startProxy(scene, dns: dns, region: automatic?.region ?? "",
                            overlay: profileJSON, username: username, password: password, port: port,
                            automatic: automatic != nil, office: automatic?.office ?? false)
                        return (box, nil, nil)
                    } catch { return (nil, nil, error.localizedDescription) }
                }
                if useTUN {
                    let session = LibboxStartLocalTUN("", scene, dns, profileJSON, username, password, port, mode == .globalProxy, &error)
                    return (session?.engine(), session, error?.localizedDescription)
                }
                let box = mode == .ai ? LibboxStartLocalProxy(profileJSON, port, &error)
                                      : LibboxStartMyIPProxy(profileJSON, port, &error)
                return (box, nil, nil)
            }.value
            guard let started else {
                if useTUN { message = failure ?? "TUN 启动失败，请检查授权与网络设置。"; return }
                message = vpn ? "公司 VPN 连接失败，请检查账号、网络和本机端口。" : "启动失败，请检查端口、线路和场景设置。"
                return
            }
            if automatic != nil, vpn { credentials = (loginScenario?.vpnID ?? "", username, password) }
            UserDefaults.standard.set(useTUN, forKey: "lastUsedTUN")
            tunnel = session
            engine = started
            vpnReady = vpn && started.companyVPNReady()
            startedAt = Date()
            diagnosticTransaction = UUID().uuidString
            sampleTraffic()
            portText = String(port)
            UserDefaults.standard.set(portText, forKey: "listenPort")
            if linked && !useTUN && !quitting {
                operation = .linking
                stateChanged?()
                await updateLink(true, port: port)
            } else {
                systemProxyActive = LocalSystemProxy.active(port: port)
            }
            monitor = Task { [weak self] in
                var ticks = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, let engine = self.engine else { return }
                    if self.busy { continue }
                    self.sampleTraffic()
                    ticks += 1
                    guard ticks.isMultiple(of: 2) else { continue }
                    if ticks == 10 {
                        self.collectUsage()
                        ticks = 0
                    }
                    if !engine.isRunning() || self.tunnel?.healthy() == false {
                        self.stop(reason: self.useTUN ? "TUN 连接或 DNS 检查失败，已停止接管。可切回系统代理。" : "连接已中断，请重新启动。")
                        return
                    }
                    if self.requiresVPN { self.vpnReady = engine.companyVPNReady() }
                    let active = LocalSystemProxy.active(port: port)
                    if active != self.systemProxyActive { self.systemProxyActive = active }
                }
            }
        }
    }

    func setProxyLink(_ enable: Bool) {
        guard !useTUN, !busy, let port = Int(portText), running || !enable else { return }
        perform(.linking) { [self] in await updateLink(enable, port: port) }
    }

    private func updateLink(_ enable: Bool, port: Int) async {
        guard await applyProxy(enable, port: port) else { return }
        if enable {
            if !linked { linkedServices = ownedServices }
        } else {
            linkedServices = []
        }
        UserDefaults.standard.set(Array(linkedServices), forKey: "linkedProxyServices")
        message = nil
    }

    private func applyProxy(_ enable: Bool, port: Int) async -> Bool {
        if !enable && ownedServices.isEmpty { return true }
        let scope = enable ? (linked ? linkedServices : nil) : ownedServices
        let (services, active) = await Task.detached(priority: .userInitiated) { [changeProxy] in
            let services = try? changeProxy(enable, port, scope)
            return (services, LocalSystemProxy.active(port: port))
        }.value
        systemProxyActive = active
        if let services {
            if enable && services.isEmpty {
                message = "没有匹配的网络服务。请先将 HTTP、HTTPS 和 SOCKS 代理都设为本机地址。"
                return false
            }
            ownedServices = services
            return true
        } else {
            message = enable ? "未能启用系统代理，请检查网络设置。本机端口仍可使用。"
                             : "未能关闭系统代理，已保留本机监听。请检查网络设置后重试。"
            return false
        }
    }

    func stop(reason: String? = nil) {
        guard let engine, let port = Int(portText) else { return }
        perform(.stopping) { [self, tunnel] in
            // Keep serving requests until every owned proxy is safely released.
            guard await applyProxy(false, port: port) else { return }
            systemProxyActive = false
            credentials = nil
            pendingLogin = nil
            showVPNLogin = false
            monitor?.cancel()
            monitor = nil
            survey?.cancel()
            vpnReady = false
            // Polling views must not acquire the engine's locks during teardown.
            self.tunnel = nil
            self.engine = nil
            usageClearedDuringShutdown = false
            let (failed, batch) = await Task.detached(priority: .userInitiated) {
                var failed = false
                do {
                    if let tunnel { try tunnel.stop() } else { try engine.stop() }
                } catch { failed = true }
                return (failed, engine.drainLocalUsage())
            }.value
            if !usageClearedDuringShutdown { usage.collect(batch) }
            message = failed ? "停止时遇到错误，请退出并重新打开。" : reason
            startedAt = nil
            diagnosticTransaction = nil
            liveTraffic.send(LocalTraffic())
            if mode == .automatic && !quitting { configureAutomaticSelection() }
        }
    }

    func prepareForTermination() async -> Bool {
        quitting = true
        let alreadyStopping = stopping
        await operationTask?.value
        if running && !alreadyStopping {
            stop()
            await operationTask?.value
        }
        guard !running else {
            quitting = false
            stateChanged?()
            return false
        }
        await usage.finish()
        return true
    }

    func copyAddress(_ scheme: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(scheme)://\(address)", forType: .string)
    }

    func tr(_ zh: String, _ en: String) -> String { zh }
    func allowDiagnosticsProbe() -> Bool { true }
    func diagnosticLineName(_ id: String) -> String? {
        plan.line(id)?.name ?? profile.lines.first { $0.id == id }?.name
    }
    func diagnosticRuleName(_ entry: ProviderConnectionEntry) -> String? {
        guard mode != .automatic, !useTUN, usesAI, let bindings = scene?.bindings, bindings.indices.contains(entry.rule - 1) else { return nil }
        return profile.ruleSets.first { $0.id == bindings[entry.rule - 1].ruleSetID }?.name
    }

    func diagnosticConnections(transactionID: String, enabled: Bool) async throws -> [ProviderConnectionEntry] {
        guard let engine, diagnosticTransaction == transactionID else { return [] }
        let raw = engine.connectionLog(transactionID, enabled: enabled)
        return try JSONDecoder().decode([ProviderConnectionEntry].self, from: Data(raw.utf8))
    }
}

extension LocalProxyModel {
    private var automaticNode: String {
        guard let upstream, let data = try? JSONEncoder().encode(upstream) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func readNetwork() -> LocalNetwork? {
        LocalNetwork.current(ssid: ssid, scenarios: scenarios, officeKeys: officeKeys)
    }

    var loginDestination: String {
        guard let scene = loginScenario else { return "公司网络" }
        if let id = scene.vpnID, let line = plan.line(id) { return scene.name + " · " + line.vpnServer }
        return scene.name
    }

    var loginScenario: CompanyScenario? {
        if let pendingLogin { return scenarios.first { $0.id == pendingLogin.scenarioID } }
        return currentScenario
    }

    var hasWiFiRules: Bool { scenarios.contains { !($0.ssids ?? []).isEmpty } }

    // An extra office Wi-Fi can be recorded once, without persisting its name
    // or changing the priority of any bundled Wi-Fi rule.
    var editableOfficeKey: String? {
        guard wifiAccess == .ready, let ssid, !ssid.isEmpty, scenarios.filter(\.isOffice).count == 1,
              LocalNetwork.wifiScenario(ssid: ssid, scenarios: scenarios, officeKeys: []) == nil,
              let key = lastNetwork?.wifiKey, key == ScenarioNetworkIdentity.key(path: nil, ssid: ssid)
        else { return nil }
        return key
    }

    func isOfficeKey(_ key: String) -> Bool { officeKeys.contains(key) }

    func setOfficeWiFi(_ key: String, enabled: Bool) {
        guard mode == .automatic, !busy, key == editableOfficeKey, lastNetwork == readNetwork() else { return }
        if enabled { officeKeys.insert(key) } else { officeKeys.remove(key) }
        UserDefaults.standard.set(officeKeys.sorted(), forKey: "officeWiFiKeys")
        requestSurvey()
    }

    func requestWiFiAccess() {
        if wifi.requestAuthorizationAndRefresh() == .openSystemSettings,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestSurvey() {
        surveyDue = .distantPast
    }

    private func configureAutomaticSelection() {
        survey?.cancel()
        survey = nil
        selection = nil
        pendingLogin = nil
        lastNetwork = nil
        switchGuard = ScenarioAutoSwitchGuard()
        wifi.stop()
        ssid = nil
        surveyStatus = ""
        guard mode == .automatic else {
            return
        }
        if hasWiFiRules { wifi.start() }
        surveyStatus = "正在识别网络…"
        requestSurvey()
        survey = Task { [weak self] in
            while !Task.isCancelled {
                await self?.surveyNetwork()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func surveyNetwork() async {
        guard mode == .automatic, !busy, !showVPNLogin else { return }
        guard let network = readNetwork() else {
            surveyStatus = running ? "等待网络恢复，保留当前场景" : "等待网络连接"
            if !running { selection = nil }
            lastNetwork = nil
            pendingLogin = nil
            return
        }
        let changed = network != lastNetwork
        guard changed || Date() >= surveyDue else { return }
        let session = diagnosticTransaction
        if changed {
            if !running { selection = nil }
            pendingLogin = nil
            lastNetwork = network
            // Let the address, resolver and Wi-Fi observations settle together.
            surveyStatus = "正在识别网络…"
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
        }
        guard !Task.isCancelled, !busy, network == readNetwork(), !showVPNLogin else { return }
        surveyDue = Date().addingTimeInterval(300)
        let region = await Task.detached(priority: .utility) { () -> String? in
            var error: NSError?
            let code = LibboxProbeLocalRegion(network.dns, network.interface, &error)
            return error == nil ? code : nil
        }.value
        guard !Task.isCancelled, mode == .automatic, !busy, !showVPNLogin,
              session == diagnosticTransaction, network == readNetwork() else { requestSurvey(); return }
        guard let target = LocalSelection.choose(network: network, region: region, scenarios: scenarios) else {
            surveyStatus = running ? "出口识别失败，保留当前场景并重试" : "暂时无法识别出口，稍后重试"
            if !running { selection = nil }
            surveyDue = Date().addingTimeInterval(15)
            return
        }
        guard let engine, let previous = selection, let session, target.needsReload(from: previous) else {
            applySelection(target)
            return
        }
        if target.usesProxyOverride && upstream == nil {
            surveyStatus = "缺少代理线路，仍在使用原场景"
            return
        }
        if previous.network == network, previous.policyID != target.policyID,
           !switchGuard.mayAutoSwitch(to: target.policyID, network: network.identity) {
            surveyStatus = "同一网络的判断有变化，暂时保留当前场景"
            surveyDue = Date().addingTimeInterval(60)
            return
        }
        guard let runtime = workspace, let destination = scenarios.first(where: { $0.id == target.scenarioID }) else { return }
        let vpn = destination.vpn
        if vpn && (credentials == nil || destination.vpnID != credentials?.vpnID) {
            let prompt = pendingLogin != target
            pendingLogin = target
            surveyStatus = "等待公司 VPN 登录，保留当前场景"
            if prompt { showVPNLogin = true; loginRequested?() }
            return
        }
        guard let port = Int(portText) else { return }
        let node = target.usesProxyOverride ? automaticNode : "", tunnelMode = useTUN
        let login = vpn ? credentials : nil
        surveyStatus = "正在准备新场景…"
        let prepared = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                try runtime.prepare(engine, scene: target.scenarioID, dns: network.dns,
                    region: target.region, node: node, username: login?.user ?? "",
                    password: login?.password ?? "", underlay: network.interface, port: port, tunnel: tunnelMode, office: target.office)
                return true
            } catch { return false }
        }.value
        guard !Task.isCancelled, !busy, diagnosticTransaction == session, readNetwork() == network else {
            if prepared { await Task.detached { try? engine.abortPreparedSwitch() }.value }
            requestSurvey()
            return
        }
        guard prepared else {
            surveyStatus = "切换失败，保留当前场景"
            if vpn && !requiresVPN {
                credentials = nil
                pendingLogin = target
                surveyStatus = "VPN 连接失败，保留当前场景"
            } else { surveyDue = Date().addingTimeInterval(30) }
            return
        }
        do {
            try engine.commitPreparedSwitch()
        } catch {
            try? engine.abortPreparedSwitch()
            surveyStatus = "切换失败，保留当前场景"
            surveyDue = Date().addingTimeInterval(30)
            return
        }
        if previous.network == network, previous.policyID != target.policyID {
            switchGuard.note(from: previous.policyID, to: target.policyID, network: network.identity)
        }
        applySelection(target)
        vpnReady = vpn && engine.companyVPNReady()
        // This also drains the old Box's traffic; never block the window on it.
        await Task.detached { try? engine.retireCommittedSwitch() }.value
    }

    private func applySelection(_ choice: LocalSelection) {
        selection = choice
        scenarioID = choice.scenarioID
        pendingLogin = nil
        surveyStatus = ""
        stateChanged?()
    }
}

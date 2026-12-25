import Foundation
import os

// The menu bar entry point is excluded from this standalone test executable.
func appLog(_ message: String) {}

@main
struct LocalProxyLifecycleTests {
    private static func loopback(_ port: UInt16, _ check: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                check(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    @MainActor
    private static func waitUntilIdle(_ model: LocalProxyModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.busy {
            precondition(ContinuousClock.now < deadline, "operation did not finish")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try checkConfiguration(root)
        precondition(AccessMode(savedValue: "MyIP 代理") == .globalProxy)
        precondition(AccessMode(savedValue: "全局代理") == .globalProxy)
        precondition(AccessMode(savedValue: "自动场景") == .automatic)
        let defaults = UserDefaults.standard
        let saved = ["linkedProxyServices", "lastUsedTUN", "listenPort"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        defaults.set(["fixture"], forKey: "linkedProxyServices")
        defaults.set(false, forKey: "lastUsedTUN")

        let releases = OSAllocatedUnfairLock(initialState: 0)
        let model = LocalProxyModel(usage: UsageHistory(file: root.appendingPathComponent("usage.sqlite"))) {
            enable, _, scope in
            precondition(scope == ["fixture"])
            // A main-actor callback must run even while the system write is pending.
            let pulse = DispatchSemaphore(value: 0)
            Task { @MainActor in pulse.signal() }
            precondition(pulse.wait(timeout: .now() + 2) == .success, "system write blocked the UI")
            if enable { return ["fixture"] }
            let attempt = releases.withLock { count in count += 1; return count }
            if attempt == 1 { throw LocalSystemProxy.Failure.write }
            for _ in 0..<9 { Thread.sleep(forTimeInterval: 0.04) }
            return []
        }
        let port = (50000...60000).lazy.map { UInt16($0) }.first { loopback($0, Darwin.bind) }!
        model.portText = String(port)
        let line = Line(id: "fixture", name: "test", type: "socks", socksServer: "127.0.0.1",
                        socksPort: 19888, socksUsername: "", socksPassword: "")
        precondition(model.select(line))
        let proxyIndex = 0
        let key = model.scene!.bindings[proxyIndex].ruleSetID
        let savedRoute = defaults.object(forKey: key)
        defer { defaults.set(savedRoute, forKey: key) }
        model.route(proxyIndex).wrappedValue = "local"
        let before = model.scene!.bindings
        var renamed = line
        renamed.name = "首尔 · 备用"
        precondition(model.select(renamed))
        precondition(model.selectedID == line.id && model.scene!.bindings == before)
        precondition(model.diagnosticLineName("local") == renamed.name)
        let group = LocalRoutes.groups(for: model)[proxyIndex]
        precondition(group.label == renamed.name && group.domains.allSatisfy { $0.label == renamed.name })
        model.start()
        try await waitUntilIdle(model)
        precondition(model.running && loopback(port, Darwin.connect))
        // The menu has a speed baseline even if the dashboard was never opened.
        let deadline = ContinuousClock.now + .seconds(5)
        while model.liveTraffic.value.downloads.isEmpty {
            precondition(ContinuousClock.now < deadline, "no traffic sample without dashboard")
            try await Task.sleep(for: .milliseconds(40))
        }

        // Quit during a failed release must keep the listener and allow retry.
        model.stop()
        let canQuit = await model.prepareForTermination()
        precondition(!canQuit && model.running && model.canToggle && model.message != nil)
        precondition(releases.withLock { $0 } == 1 && loopback(port, Darwin.connect))

        let start = ProcessInfo.processInfo.systemUptime
        model.stop()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition(model.stopping && model.locked && !model.canToggle)
        model.stop()
        model.start()
        model.setProxyLink(false)
        let tick = await Task { @MainActor in ProcessInfo.processInfo.systemUptime - start }.value
        try await waitUntilIdle(model)
        precondition(!model.running && model.canStart && model.linked && model.message == nil)
        precondition(model.liveTraffic.value.downloads.isEmpty && model.liveTraffic.value.totalBytes == 0)
        precondition(releases.withLock { $0 } == 2 && !loopback(port, Darwin.connect))
        print(String(format: "Stop handler %.2f ms, next main actor task %.2f ms", elapsed * 1000, tick * 1000))

        model.start()
        try await waitUntilIdle(model)
        precondition(model.running)
        model.stop()
        let ready = await model.prepareForTermination()
        precondition(ready && !model.running && releases.withLock { $0 } == 3)
        print("LocalProxyLifecycleTests passed")
    }
}

private final class TestSecrets: LocalSecrets, @unchecked Sendable {
    var items = [String:Data]()
    var remaining = 50
    func add(_ data: Data, id: String) throws {
        guard remaining > 0 else { throw ConfigurationError.keychain }
        remaining -= 1
        items[id] = data
    }
    func read(_ id: String) throws -> Data {
        guard let data = items[id] else { throw ConfigurationError.keychain }
        return data
    }
    func remove(_ id: String) { items.removeValue(forKey:id) }
}

private func checkConfiguration(_ root: URL) throws {
    let directory = ProcessInfo.processInfo.environment["XDIAL_TEST_PRESET_DIR"] ?? ""
    let preset = try LocalPlan.template(directory)
    let secrets = TestSecrets()
    let store = LocalConfigurationStore(directory:root.appendingPathComponent("config"), secrets:secrets)
    var doc = try store.load(template:preset)
    let original = try doc.compile(directory)
    let choices = try doc.resolveScenes(original)
    precondition(choices.count == preset.scenarios.count && !choices.isEmpty)
    let user = UUID().uuidString, password = UUID().uuidString
    let node = Line(id:"managed-test",name:"line",type:"socks",socksServer:"proxy.example",
                    socksPort:1080,socksUsername:user,socksPassword:password)
    precondition(doc.importedName(for: node) == node.name)
    doc.lines.append(node)
    precondition(doc.importedName(for: node) == "line · 2")
    var unsafe = node
    unsafe.name = "node-" + password
    precondition(doc.importedName(for: unsafe) == "SOCKS5")
    let custom = ManagedRule(name:"test",domains:["example.com"],cidrs:["192.0.2.0/24"])
    doc.custom = [custom]
    let scene = Scenario(id:"copy",name:"copy",matchSSIDs:["test-office"],
                         bindings:[RuleBinding(ruleSetID:custom.id,lineID:node.id)],defaultLineID:doc.directID)
    doc.scenarios.append(scene)
    doc.regions["NZ"] = scene.id
    _ = try doc.compile(directory)
    try store.save(doc,replacing:preset)
    let file = store.directory.appendingPathComponent("workspace.json")
    let raw = try String(contentsOf:file,encoding:.utf8)
    precondition(!raw.contains(user) && !raw.contains(password) && secrets.items.count == 1)
    var renamed = doc
    renamed.lines[renamed.lines.count - 1].name = "办公 · 东京"
    let keys = secrets.items
    try store.save(renamed, replacing: doc)
    let restored = try store.load(template:preset)
    precondition(restored.line(node.id)?.name == "办公 · 东京" && secrets.items == keys)
    precondition(restored.line(node.id)?.socksPassword == password)
    precondition(restored.scenarios == doc.scenarios && restored.regions == doc.regions)
    var checked = restored
    let updated = try checked.resolveScenes(restored.compile(directory))
    precondition(updated.first(where: { $0.id == scene.id })?.isOffice == false)
    precondition(updated.filter(\.isOffice).map(\.id) == choices.filter(\.isOffice).map(\.id))
    var changed = restored
    changed.lines[changed.lines.count - 1].socksPassword = UUID().uuidString
    var extra = node
    extra.id = "managed-second"
    changed.lines.append(extra)
    secrets.remaining = 1
    do {
        try store.save(changed,replacing:restored)
        preconditionFailure("must fail before publishing")
    } catch ConfigurationError.keychain {}
    let after = try store.load(template:preset)
    precondition(after.socks == restored.socks && secrets.items.count == 1)
    try store.save(preset,replacing:after)
    precondition(secrets.items.isEmpty)
    print("Configuration round-trip and Keychain rollback passed, scenarios", choices.count)
}

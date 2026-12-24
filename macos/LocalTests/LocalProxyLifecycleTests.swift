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
        precondition(model.install([line], source: "test"))
        model.start()
        try await waitUntilIdle(model)
        precondition(model.running && loopback(port, Darwin.connect))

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

// Standalone tests with injected reads and writes. No machine settings are used.
import Foundation

@main
struct LocalSystemProxyTests {
    typealias Proxy = LocalSystemProxy
    static let port = 5181

    static func main() throws {
        var settings: [String: Any] = ["ExceptionsList": ["*.example"]]
        let keys = ["HTTP", "HTTPS", "SOCKS"]
        for key in keys {
            settings[key + "Proxy"] = "127.0.0.1"
            settings[key + "Port"] = port
            settings[key + "Enable"] = 0
        }
        for (key, value) in ["HTTPPort": 10808, "HTTPSProxy": "other.example", "SOCKSUser": "name",
                             "ProxyAutoConfigEnable": 1, "ProxyAutoDiscoveryEnable": 1] as [String: Any] {
            var other = settings
            other[key] = value
            precondition(!Proxy.eligible(other, port: port))
        }
        var table = ["one": settings, "two": settings]
        var writes = 0
        var fail = false
        func read() -> [String: Proxy.Service] {
            Dictionary(uniqueKeysWithValues: table.map { ($0.key, Proxy.Service(name: $0.key, settings: $0.value)) })
        }
        func write(_ command: String, _ name: String, _ enabled: Bool) throws {
            let key = ["-setwebproxystate": "HTTP", "-setsecurewebproxystate": "HTTPS",
                       "-setsocksfirewallproxystate": "SOCKS"][command]!
            if fail && enabled && key == "HTTP" { throw Proxy.Failure.write }
            table[name]![key + "Enable"] = enabled ? 1 : 0
            writes += 1
        }
        func set(_ enabled: Bool, _ ids: Set<String>?) throws -> Set<String> {
            try Proxy.setEnabled(enabled, port: port, services: ids, read: read, write: write)
        }

        let ids = try set(true, ["one"])
        precondition(ids == ["one"] && writes == 3)
        _ = try set(true, ids)
        precondition(writes == 3 && NSDictionary(dictionary: table["two"]!).isEqual(to: settings))
        table["one"]!["HTTPSPort"] = 10808
        _ = try set(false, ids)
        precondition(writes == 5 && table["one"]!["HTTPSEnable"] as? Int == 1)
        precondition(table["one"]!["HTTPSPort"] as? Int == 10808)
        precondition(table["one"]!["ExceptionsList"] as? [String] == ["*.example"])
        table["one"] = settings
        fail = true
        do {
            _ = try set(true, ids)
            preconditionFailure("expected failure")
        } catch Proxy.Failure.write {
            precondition(NSDictionary(dictionary: table["one"]!).isEqual(to: settings))
        }
        fail = false
        let all = try set(true, nil)
        precondition(all == ["one", "two"])
        _ = try set(false, all)
        precondition(table.values.allSatisfy { NSDictionary(dictionary: $0).isEqual(to: settings) })
        print("System proxy tests passed")
    }
}

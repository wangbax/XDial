import Foundation
import SystemConfiguration

/// Follow the listener only for services the user linked. Never write a host,
/// port, password, bypass list, PAC URL or network service identifier.
enum LocalSystemProxy {
    enum Failure: Error { case unavailable, write }
    private static let protocols = [
        ("HTTPS", "-setsecurewebproxystate"),
        ("HTTP", "-setwebproxystate"),
        ("SOCKS", "-setsocksfirewallproxystate")
    ]

    static func matches(_ settings: [String: Any], key: String, port: Int) -> Bool {
        settings[key + "Proxy"] as? String == "127.0.0.1" &&
        settings[key + "Port"] as? Int == port &&
        (settings[key + "User"] as? String ?? "").isEmpty &&
        (settings[key + "Authenticated"] as? Int ?? 0) == 0
    }

    static func eligible(_ settings: [String: Any], port: Int) -> Bool {
        (settings["ProxyAutoConfigEnable"] as? Int ?? 0) == 0 &&
        (settings["ProxyAutoDiscoveryEnable"] as? Int ?? 0) == 0 &&
        protocols.allSatisfy { matches(settings, key: $0.0, port: port) }
    }

    static func active(port: Int) -> Bool {
        guard let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return false }
        return eligible(settings, port: port) &&
            protocols.allSatisfy { settings[$0.0 + "Enable"] as? Int == 1 }
    }

    struct Service {
        let name: String
        let settings: [String: Any]
    }

    private static func current() throws -> [String: Service] {
        guard let prefs = SCPreferencesCreate(nil, "XDial" as CFString, nil),
              let location = SCNetworkSetCopyCurrent(prefs),
              let networks = SCNetworkSetCopyServices(location) as? [SCNetworkService] else {
            throw Failure.unavailable
        }
        var result: [String: Service] = [:]
        for network in networks {
            guard let id = SCNetworkServiceGetServiceID(network) as String?,
                  let name = SCNetworkServiceGetName(network) as String?,
                  let proxy = SCNetworkServiceCopyProtocol(network, kSCNetworkProtocolTypeProxies),
                  let values = SCNetworkProtocolGetConfiguration(proxy) as? [String: Any] else { continue }
            result[id] = Service(name: name, settings: values)
        }
        return result
    }

    private static func change(_ command: String, service: String, enabled: Bool) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = [command, service, enabled ? "on" : "off"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.write }
    }

    /// Only a user opt-in may discover new services. On release check each
    /// protocol individually so another app's replacement remains untouched.
    static func setEnabled(_ enable: Bool, port: Int, services: Set<String>?,
                           read: () throws -> [String: Service] = current,
                           write: (String, String, Bool) throws -> Void = change) throws -> Set<String> {
        guard (1024...65535).contains(port), enable || services != nil else { throw Failure.unavailable }
        let initial = try read()
        var selected = Set<String>()
        var changed: [(String, String, String)] = []
        do {
            for (id, service) in initial where services?.contains(id) ?? true {
                if enable {
                    guard eligible(service.settings, port: port) else { continue }
                    selected.insert(id)
                }
                for (key, command) in protocols {
                    guard let current = try read()[id], current.name == service.name,
                          matches(current.settings, key: key, port: port),
                          (current.settings[key + "Enable"] as? Int == 1) != enable else { continue }
                    if enable && !eligible(current.settings, port: port) { throw Failure.write }
                    try write(command, current.name, enable)
                    changed.append((id, key, command))
                    guard let after = try read()[id]?.settings, matches(after, key: key, port: port),
                          (after[key + "Enable"] as? Int == 1) == enable else { throw Failure.write }
                }
            }
            return selected
        } catch {
            for (id, key, command) in changed.reversed() {
                guard let current = try? read()[id], matches(current.settings, key: key, port: port),
                      (current.settings[key + "Enable"] as? Int == 1) == enable else { continue }
                try? write(command, current.name, !enable)
            }
            throw error
        }
    }
}

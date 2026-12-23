import Foundation
import SystemConfiguration

struct CompanyScenario: Decodable, Identifiable {
    let id, name: String
    let vpn, preferred: Bool
    let rules: Int
    var ssids: [String]?
    var regions: [String]?
}

struct LocalNetwork: Equatable, Sendable {
    let interface: String
    let dns: String
    let identity: String
    let wifiScenario: String?

    static func current(ssid: String?, scenarios: [CompanyScenario]) -> Self? {
        func state(_ entity: String) -> [String: Any]? {
            SCDynamicStoreCopyValue(nil, "State:/Network/\(entity)" as CFString) as? [String: Any]
        }
        guard let ip = state("Global/IPv4"), let name = ip["PrimaryInterface"] as? String,
              let service = ip["PrimaryService"] as? String,
              let dns = systemDNS() else { return nil }
        let addresses = state("Service/\(service)/IPv4")?["Addresses"] as? [String] ?? []
        let path = [name, service, ip["Router"] as? String ?? "", addresses.joined(separator: ","), dns].joined(separator: "|")
        let wifi = ScenarioAutoDecision.wifiPick(ssid: ssid, rules: scenarios.map {
            .init(scenarioID: $0.id, ssids: $0.ssids ?? [])
        })
        return LocalNetwork(interface: name, dns: dns, identity: ScenarioNetworkIdentity.key(path: path, ssid: ssid),
                            wifiScenario: wifi?.scenarioID)
    }

    static func systemDNS() -> String? {
        guard let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any],
              let servers = state[kSCPropNetDNSServerAddresses as String] as? [String], !servers.isEmpty,
              let data = try? JSONEncoder().encode(servers) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

struct LocalSelection: Equatable, Sendable {
    let network: LocalNetwork
    let region: String
    let scenarioID: String

    static func choose(network: LocalNetwork, region: String?, scenarios: [CompanyScenario]) -> Self? {
        guard let code = region?.uppercased(), code != "XX", code.count == 2,
              code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        var regions: [String: String] = [:]
        for scene in scenarios {
            for key in scene.regions ?? [] { regions[key] = scene.id }
        }
        let regional = ScenarioAutoDecision.regionPick(countryCode: code, regionScenarios: regions,
                                                        scenarioIDs: scenarios.map(\.id))
        guard let id = network.wifiScenario ?? regional?.scenarioID, scenarios.contains(where: { $0.id == id })
        else { return nil }
        return Self(network: network, region: code, scenarioID: id)
    }

    var usesMyIP: Bool { ["CN", "HK", "MO"].contains(region) }
    var policyID: String { scenarioID + (usesMyIP ? "/myip" : "/preset") }
    var reason: String {
        let name = Locale(identifier: "zh-Hans").localizedString(forRegionCode: region) ?? region
        return (network.wifiScenario == nil ? "按地区" : "Wi-Fi 匹配") + " · 出口在" + name
    }

    func needsReload(from previous: Self) -> Bool {
        network != previous.network || policyID != previous.policyID
    }
}

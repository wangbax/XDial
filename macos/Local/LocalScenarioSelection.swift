import CoreWLAN
import Foundation
import SystemConfiguration

struct DomainRoute: Decodable, Identifiable, Equatable {
    let domain, outbound: String
    var alternative: String?
    var id: String { domain }

    // Match the scene preview's "socks:<name>" representation only in the
    // view model. Routing and saved bindings always use the stable line ID.
    static func displayExit(_ id: String, proxyName: String?) -> String {
        guard id == "local", let proxyName, !proxyName.isEmpty else { return id }
        return "socks:" + proxyName
    }

    static func label(_ exit: String) -> String {
        switch exit {
        case "direct": "直连"
        case "vpn": "公司 VPN"
        case "local": "未选择代理"
        default: exit.hasPrefix("socks:") ? String(exit.dropFirst(6)) : "待确认"
        }
    }

    var label: String {
        let primary = Self.label(outbound)
        guard let alternative else { return primary }
        return "\(primary) · IP 等规则可改走\(Self.label(alternative))"
    }
}

struct ServiceRoutes: Decodable {
    let name: String
    let allowsProxyOverride: Bool
    let domains: [DomainRoute]

    enum CodingKeys: String, CodingKey {
        case name, domains
        case allowsProxyOverride = "overrideMyIP"
    }

    func routes(usesProxyOverride: Bool, proxyName: String?) -> [DomainRoute] {
        guard usesProxyOverride && allowsProxyOverride else { return domains }
        let exit = DomainRoute.displayExit("local", proxyName: proxyName)
        return domains.map { DomainRoute(domain: $0.domain, outbound: exit) }
    }
}

struct CompanyScenario: Decodable, Identifiable {
    let id, name: String
    let vpn, preferred: Bool
    var vpnID: String?
    let rules: Int
    var ssids: [String]?
    var regions: [String]?
    var defaultOutbound: String?
    var services: [ServiceRoutes]?

    var office: Bool?
    var isOffice: Bool { office ?? (!vpn && !(ssids ?? []).isEmpty && (regions ?? []).isEmpty) }
}

struct LocalNetwork: Equatable, Sendable {
    let interface: String
    let dns: String
    let identity: String
    let wifiScenario: String?
    var wifiKey: String? = nil

    static func wifiScenario(ssid: String?, scenarios: [CompanyScenario], officeKeys: Set<String>) -> String? {
        guard let ssid, !ssid.isEmpty else { return nil }
        if let pick = ScenarioAutoDecision.wifiPick(ssid: ssid, rules: scenarios.map({
            .init(scenarioID: $0.id, ssids: $0.ssids ?? [])
        })) { return pick.scenarioID }
        guard officeKeys.contains(ScenarioNetworkIdentity.key(path: nil, ssid: ssid)) else { return nil }
        let offices = scenarios.filter(\.isOffice)
        return offices.count == 1 ? offices.first?.id : nil
    }

    static func current(ssid: String?, scenarios: [CompanyScenario], officeKeys: Set<String>) -> Self? {
        func state(_ entity: String) -> [String: Any]? {
            SCDynamicStoreCopyValue(nil, "State:/Network/\(entity)" as CFString) as? [String: Any]
        }
        guard let ip = state("Global/IPv4"), let name = ip["PrimaryInterface"] as? String,
              let service = ip["PrimaryService"] as? String,
              let dns = systemDNS() else { return nil }
        let addresses = state("Service/\(service)/IPv4")?["Addresses"] as? [String] ?? []
        let path = [name, service, ip["Router"] as? String ?? "", addresses.joined(separator: ","), dns].joined(separator: "|")
        // An associated Wi-Fi may be idle while Ethernet carries the traffic.
        let activeSSID = (CWWiFiClient.shared().interfaceNames() ?? []).contains(name) ? ssid : nil
        return LocalNetwork(interface: name, dns: dns, identity: ScenarioNetworkIdentity.key(path: path, ssid: activeSSID),
                            wifiScenario: wifiScenario(ssid: activeSSID, scenarios: scenarios, officeKeys: officeKeys),
                            wifiKey: activeSSID.map { ScenarioNetworkIdentity.key(path: nil, ssid: $0) })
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
    let office: Bool

    static func choose(network: LocalNetwork, region: String?, scenarios: [CompanyScenario]) -> Self? {
        let code = region?.uppercased() ?? ""
        let valid = code != "XX" && code.count == 2 && code.allSatisfy { $0.isASCII && $0.isLetter }
        if let wifi = scenarios.first(where: { $0.id == network.wifiScenario }), wifi.isOffice {
            return Self(network: network, region: valid ? code : "", scenarioID: wifi.id, office: true)
        }
        guard valid else { return nil }
        var regions: [String: String] = [:]
        for scene in scenarios {
            for key in scene.regions ?? [] { regions[key] = scene.id }
        }
        let regional = ScenarioAutoDecision.regionPick(countryCode: code, regionScenarios: regions,
                                                        scenarioIDs: scenarios.map(\.id))
        guard let id = network.wifiScenario ?? regional?.scenarioID, scenarios.contains(where: { $0.id == id })
        else { return nil }
        return Self(network: network, region: code, scenarioID: id, office: false)
    }

    var usesProxyOverride: Bool { office || ["CN", "HK", "MO"].contains(region) }
    var policyID: String { scenarioID + (usesProxyOverride ? "/proxy" : "/preset") }
    var reason: String {
        let source = office ? "公司 Wi-Fi" : (network.wifiScenario == nil ? "按地区" : "Wi-Fi 匹配")
        guard !region.isEmpty else { return source + " · 出口地区未知" }
        let name = Locale(identifier: "zh-Hans").localizedString(forRegionCode: region) ?? region
        return source + " · 出口在" + name
    }

    func needsReload(from previous: Self) -> Bool {
        network != previous.network || policyID != previous.policyID
    }
}

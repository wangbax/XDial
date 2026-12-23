import Foundation

@main
struct LocalScenarioSelectionTests {
    static func main() {
        let scenes = [
            CompanyScenario(id: "office", name: "Wi-Fi", vpn: false, preferred: false, rules: 0, ssids: ["Example"]),
            CompanyScenario(id: "mainland", name: "A", vpn: true, preferred: true, rules: 2, regions: ["CN"]),
            CompanyScenario(id: "hkmo", name: "B", vpn: true, preferred: false, rules: 3, regions: ["HK", "MO"]),
            CompanyScenario(id: "other", name: "C", vpn: true, preferred: false, rules: 4, regions: ["*"])
        ]
        func pick(_ code: String?, _ wifi: String? = nil, path: String = "first") -> LocalSelection? {
            let link = LocalNetwork(interface: "en0", dns: "[]", identity: path, wifiScenario: wifi)
            return LocalSelection.choose(network: link, region: code, scenarios: scenes)
        }
        for code in ["CN", "cn", "HK", "MO"] {
            let selected = pick(code)!
            precondition(selected.scenarioID == (code.uppercased() == "CN" ? "mainland" : "hkmo"))
            precondition(selected.usesMyIP && pick(code, "office")?.scenarioID == "office")
            precondition(pick(code, "office")?.usesMyIP == true)
        }
        for code in ["SG", "JP", "US", "TW"] {
            precondition(pick(code)?.scenarioID == "other" && pick(code)?.usesMyIP == false)
            precondition(pick(code, "office")?.usesMyIP == true)
            precondition(pick(code, "office")?.office == true)
        }
        for code in [nil, "T1", "XX", "?", ""] as [String?] {
            precondition(pick(code) == nil)
            precondition(pick(code, "office")?.usesMyIP == true && pick(code, "office")?.region == "")
        }
        let fixture = #"""
        {"id":"office","name":"Example","vpn":false,"preferred":true,"rules":0,"defaultOutbound":"direct","services":[
          {"name":"OpenAI","overrideMyIP":false,"domains":[{"domain":"openai.com","outbound":"direct"},{"domain":"chatgpt.com","outbound":"vpn"}]},
          {"name":"Gemini","overrideMyIP":true,"domains":[{"domain":"gemini.google.com","outbound":"direct","alternative":"vpn"}]}
        ]}
        """#
        let preview = try! JSONDecoder().decode(CompanyScenario.self, from: Data(fixture.utf8))
        precondition(preview.defaultOutbound == "direct")
        let services = preview.services!
        precondition(services[0].routes(usesMyIP: true).map(\.label) == ["直连", "公司 VPN"])
        for code in ["CN", "HK", "MO", "SG"] {
            let routes = services[1].routes(usesMyIP: pick(code)!.usesMyIP)
            if code == "SG" {
                precondition(routes[0].label == "直连 · IP 等规则可改走公司 VPN")
            } else {
                precondition(routes[0].label == "MyIP" && routes[0].alternative == nil)
            }
        }
        let office = pick("SG", "office")!
        precondition(services[1].routes(usesMyIP: office.usesMyIP)[0].label == "MyIP")
        let abroad = pick("sg")!
        precondition(office.region == "SG" && office.scenarioID == "office" && office.usesMyIP)
        precondition(abroad.scenarioID == "other" && !abroad.usesMyIP && !abroad.office)
        precondition(office.needsReload(from: abroad) && abroad.needsReload(from: office))
        precondition(!office.needsReload(from: pick("CN", "office")!))
        precondition(!office.needsReload(from: pick(nil, "office")!))
        let extra = ScenarioNetworkIdentity.key(path: nil, ssid: "Extra")
        let rules = scenes + [
            CompanyScenario(id: "guest", name: "Guest", vpn: true, preferred: false, rules: 2, ssids: ["Guest"])
        ]
        func match(_ ssid: String?, _ keys: Set<String> = []) -> String? {
            LocalNetwork.wifiScenario(ssid: ssid, scenarios: rules, officeKeys: keys)
        }
        precondition(match("Example") == "office" && match(" Example ") == "office")
        precondition(match("Extra") == nil && match("Extra", [extra]) == "office")
        precondition(match("Guest", [ScenarioNetworkIdentity.key(path: nil, ssid: "Guest")]) == "guest")
        precondition(match("Away", [extra]) == nil && match(nil, [extra]) == nil)
        let guest = LocalNetwork(interface: "en0", dns: "[]", identity: "guest", wifiScenario: "guest")
        precondition(LocalSelection.choose(network: guest, region: "SG", scenarios: rules)?.usesMyIP == false)
        precondition(!pick("HK")!.needsReload(from: pick("MO")!))
        precondition(pick("SG", path: "new")!.needsReload(from: pick("SG")!))
        precondition(!pick("SG")!.needsReload(from: pick("JP")!))
        print("LocalScenarioSelectionTests passed")
    }
}

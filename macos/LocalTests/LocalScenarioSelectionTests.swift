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
            precondition(pick(code, "office")?.usesMyIP == false)
        }
        for code in [nil, "T1", "XX", "?", ""] as [String?] {
            precondition(pick(code) == nil && pick(code, "office") == nil)
        }
        precondition(pick("SG", "office")!.needsReload(from: pick("CN", "office")!))
        precondition(!pick("HK")!.needsReload(from: pick("MO")!))
        precondition(pick("SG", path: "new")!.needsReload(from: pick("SG")!))
        precondition(!pick("SG")!.needsReload(from: pick("JP")!))
        print("LocalScenarioSelectionTests passed")
    }
}

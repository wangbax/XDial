import Foundation
import Libbox

/// Only ids and matching resources enter the preview. Never pass credentials
/// or subscription URLs, and never query DNS just to draw a page.
struct MobileAIService: Decodable, Identifiable, Equatable {
    struct Route: Decodable, Identifiable, Equatable {
        let domain: String
        let targets: [String]
        var id: String { domain }
    }
    let name: String
    let recommended: Bool
    let routes: [Route]
    var id: String { name }
    private var prefix: String { "xdial-ai-" + name.lowercased() + "-" }

    static func preview(_ profile: Profile, scenario: Scenario) -> [Self] {
        let used = Set(scenario.bindings.map(\.ruleSetID))
        var input = Profile()
        input.scenarios = [scenario]
        input.ruleSets = profile.ruleSets.filter { used.contains($0.id) }.map(sanitized)
        guard let data = try? JSONEncoder().encode(input) else { return [] }
        let raw = LibboxMobileAIServiceRoutes(String(decoding: data, as: UTF8.self))
        return (try? JSONDecoder().decode([Self].self, from: Data(raw.utf8))) ?? []
    }

    private static func sanitized(_ rule: RuleSet) -> RuleSet {
        var result = rule
        result.url = ""
        result.conditions = rule.conditions.map(sanitized)
        return result
    }

    /// A custom rule with the same title, or a template edited by hand,
    /// belongs to the user. Never mutate it or its other scenario bindings.
    func matches(_ rule: RuleSet) -> Bool {
        rule.id.hasPrefix(prefix) && rule.type == "manual" && rule.enabled && !rule.invert
            && rule.domains == routes.map(\.domain) && rule.cidrs.isEmpty && rule.conditions.isEmpty
            && rule.applications.isEmpty && rule.processes.isEmpty && rule.nativeRule == nil
    }

    func apply(lineID: String?, to scenarioID: String, in profile: inout Profile) {
        guard let index = profile.scenarios.firstIndex(where: { $0.id == scenarioID }),
              lineID == nil || profile.lines.contains(where: { $0.id == lineID && $0.enabled }) else { return }
        let candidates = profile.ruleSets.filter(matches)
        let ids = Set(candidates.map(\.id))
        var scene = profile.scenarios[index]
        scene.bindings.removeAll { ids.contains($0.ruleSetID) }
        scene.matchOrder.removeAll(where: ids.contains)
        if let lineID {
            let rule = candidates.first ?? RuleSet(
                id: prefix + UUID().uuidString.lowercased(), name: "AI · " + name,
                type: "manual", domains: routes.map(\.domain)
            )
            if candidates.isEmpty { profile.ruleSets.append(rule) }
            // Keep system checks pinned and preserve imported interleaving.
            let position = scene.bindings.prefix { RuleSet.isConnectivityTestRuleID($0.ruleSetID) }.count
            scene.bindings.insert(RuleBinding(ruleSetID: rule.id, lineID: lineID), at: position)
            if !scene.matchOrder.isEmpty {
                let pos = scene.matchOrder.prefix(while: RuleSet.isConnectivityTestRuleID).count
                scene.matchOrder.insert(rule.id, at: pos)
            }
        }
        profile.scenarios[index] = scene
    }
}

extension Profile {
    func mobileTargetName(_ id: String, chinese: Bool) -> String {
        if id.hasPrefix("sub:"), let sub = subscriptions.first(where: { "sub:" + $0.id == id }) {
            return sub.name + (sub.enabled ? "" : (chinese ? "（停用）" : " (off)"))
        }
        guard let line = lines.first(where: { "port:" + $0.id == id }) else {
            return chinese ? "缺少线路" : "Missing line"
        }
        let name = line.type == "direct" ? (chinese ? "直连" : "Direct") : line.name
        return name + (line.enabled ? "" : (chinese ? "（停用）" : " (off)"))
    }
}

/// Per-device region assignments complement a bundled seed. No SSIDs,
/// credentials or private preset contents are copied to preferences.
enum MobileRegionMap {
    static let storageKey = "xdial.mobile.region-edits.v1"
    static func effective(for profile: Profile, defaults: UserDefaults = .standard,
                          seed: [String: String] = MobileSeed.bundled?.regionScenarios ?? [:]) -> [String: String] {
        var map = seed
        let ids = Set(profile.scenarios.map(\.id))
        for (code, target) in defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:] {
            if target.isEmpty { map.removeValue(forKey: code) }
            else if ids.contains(target) { map[code] = target }
        }
        return map.filter { ids.contains($0.value) }
    }

    static func save(_ map: [String: String], for profile: Profile, defaults: UserDefaults = .standard,
                     seed: [String: String] = MobileSeed.bundled?.regionScenarios ?? [:]) {
        let ids = Set(profile.scenarios.map(\.id))
        var edits = map.filter { ids.contains($0.value) && $0.value != seed[$0.key] }
        for (code, id) in seed where ids.contains(id) && map[code] == nil { edits[code] = "" }
        defaults.set(edits, forKey: storageKey)
    }
}

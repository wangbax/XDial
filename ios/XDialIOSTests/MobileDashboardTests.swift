import XCTest
@testable import XDial

final class MobileDashboardTests: XCTestCase {
    private func profile() -> Profile {
        var p = Profile()
        p.lines = [
            Line(id: "direct", name: "Direct", type: "direct"),
            Line(id: "custom", name: "Aurora", type: "socks", socksServer: "proxy.example.org"),
            Line(id: "office-line", name: "Office", type: "vpn")
        ]
        p.ruleSets = [
            RuleSet(id: "original", name: "OpenAI", type: "manual", domains: ["openai.com"]),
            RuleSet(id: "prior", name: "Gemini", type: "manual", domains: ["google.com"])
        ]
        p.scenarios = [
            Scenario(id: "office", name: "Office", matchSSIDs: ["Example Office"], defaultLineID: "direct"),
            Scenario(id: "domestic", name: "Domestic",
                     bindings: [RuleBinding(ruleSetID: "prior", lineID: "office-line"),
                                RuleBinding(ruleSetID: "original", lineID: "office-line")],
                     defaultLineID: "direct", matchOrder: ["original", "prior"]),
            Scenario(id: "overseas", name: "Overseas", defaultLineID: "direct")
        ]
        p.activeScenarioID = "office"
        return p
    }

    func testOverridesRespectOtherScenariosAndImportedPriority() throws {
        var p = profile()
        let previous = p.scenarios
        let services = MobileAIService.preview(p, scenario: p.scenarios[1])
        XCTAssertEqual(services.map(\.name), ["OpenAI", "Gemini", "Claude"])
        let recommended = services.filter(\.recommended)
        for _ in 0..<2 {
            for service in recommended { service.apply(lineID: "custom", to: "domestic", in: &p) }
        }
        XCTAssertEqual(p.scenarios[0], previous[0])
        XCTAssertEqual(p.scenarios[2], previous[2])
        XCTAssertEqual(p.ruleSets.count, 4)
        XCTAssertEqual(p.scenarios[1].matchOrder.suffix(2), ["original", "prior"])
        let routes = MobileAIService.preview(p, scenario: p.scenarios[1])
        XCTAssertEqual(routes.first, services.first)
        XCTAssertEqual(routes.first?.routes.first?.targets, ["port:office-line"])
        XCTAssertEqual(routes.filter(\.recommended).flatMap(\.routes).count, 11)
        XCTAssertTrue(routes.filter(\.recommended).flatMap(\.routes).allSatisfy { $0.targets == ["port:custom"] })
        p.lines[1].name = "New name"
        XCTAssertEqual(p.mobileTargetName("port:custom", chinese: true), "New name")
        for service in recommended { service.apply(lineID: nil, to: "domestic", in: &p) }
        XCTAssertEqual(p.scenarios, previous)
        XCTAssertEqual(MobileAIService.preview(p, scenario: p.scenarios[1]), services)
    }

    func testWiFiWinsOverSingaporeAndOnlyAssignedScenesGainProxy() throws {
        var p = profile()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seed = ["CN": "domestic", "*": "overseas", "JP": "domestic"]
        let map = ["CN": "domestic", "HK": "domestic", "MO": "domestic", "SG": "overseas", "*": "overseas"]
        MobileRegionMap.save(map, for: p, defaults: defaults, seed: seed)
        let regions = MobileRegionMap.effective(for: p, defaults: defaults, seed: seed)
        XCTAssertEqual(regions, map)
        let services = MobileAIService.preview(p, scenario: p.scenarios[0])
        for id in ["office", "domestic"] {
            for service in services where service.recommended { service.apply(lineID: "custom", to: id, in: &p) }
        }
        p.ensureConnectivityTestConfiguration()
        func pick(_ code: String, wifi: String? = nil) -> String? {
            ScenarioAutoPicker.pick(for: .init(ssid: wifi, countryCode: code), scenarios: p.scenarios,
                                    regionScenarios: regions)?.scenarioID
        }
        XCTAssertEqual(pick("SG", wifi: "Example Office"), "office")
        XCTAssertEqual(pick("SG"), "overseas")
        for code in ["CN", "HK", "MO"] { XCTAssertEqual(pick(code), "domestic") }
        XCTAssertEqual(pick("JP"), "overseas")
        XCTAssertTrue(MobileAIService.preview(p, scenario: p.scenarios[2]).flatMap(\.routes)
            .allSatisfy { $0.targets == ["port:direct"] })
        let policy = WiFiVPNPolicy.make(profile: p, modes: [:], automatic: true)
        XCTAssertEqual(policy.scenario("office")?.vpnOff, false)
        XCTAssertEqual(p.connectivityOutboundBinding(for: p.scenarios[0])?.lineID, "custom")
        p.scenarios.removeFirst()
        XCTAssertEqual(pick("SG", wifi: "Example Office"), "overseas")
    }

    func testDomainHistoryAggregatesAndTrimsOldestFirst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try UsageDatabase(file: dir.appendingPathComponent("session.sqlite"))
        XCTAssertThrowsError(try db.setLimit(0))
        let now = Int64(Date().timeIntervalSince1970 / 60)
        for day in 1...4 {
            try db.append((0..<3800).map { id in
                UsageDelta(minute: now - Int64(day * 1440), host: "old-\(day)-\(id).\(String(repeating: "x", count: 51)).example",
                           exit: "socks", downloadBytes: 42, uploadBytes: 5)
            })
        }
        let recent = UsageDelta(minute: now, host: "recent.example", exit: "direct", downloadBytes: 15, uploadBytes: 5)
        try db.append([recent, recent])
        let before = try db.report(.init(period: .all))
        XCTAssertGreaterThan(before.diskBytes, 1_000_000)
        try db.setLimit(1)
        let after = try db.report(.init(period: .all))
        XCTAssertLessThanOrEqual(after.diskBytes, 1_000_000)
        XCTAssertLessThan(after.count, before.count)
        XCTAssertEqual(try db.report(.init(period: .all, query: "old-4-")).count, 0)
        let today = try db.report(.init(exit: .direct, query: "recent"))
        XCTAssertEqual(today.rows.count, 1)
        XCTAssertEqual(today.total, UsageBytes(down: 30, up: 10))
        try db.clear()
        XCTAssertEqual(try db.report(.init(period: .all)).count, 0)
    }
}

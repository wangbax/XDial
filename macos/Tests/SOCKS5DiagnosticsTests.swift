import XCTest

final class SOCKS5DiagnosticsTests: XCTestCase {
    func testSOCKS5LineRoundTripAndRedaction() throws {
        let line = Line(id: "example", name: "Example", type: "socks",
                        socksServer: "proxy.example", socksPort: 1234,
                        socksUsername: "sample-account", socksPassword: "sample-pass")
        let data = try JSONEncoder().encode(line)
        XCTAssertEqual(try JSONDecoder().decode(Line.self, from: data), line)
        let json = try JSONSerialization.jsonObject(with: data)
        let safe = try XCTUnwrap(DebugStateRedactor.redactSecrets(json) as? [String: Any])
        XCTAssertEqual(safe["socks_username"] as? String, "***")
        XCTAssertEqual(safe["socks_password"] as? String, "***")
        XCTAssertEqual(safe["socks_port"] as? Int, 1234)
    }

    func testSeedDoesNotSendCredentialsToAChangedSOCKS5Endpoint() {
        var fresh = Line(id: "proxy", name: "Proxy", type: "socks", socksServer: "proxy.example")
        var saved = fresh
        saved.socksUsername = "sample-account"
        saved.socksPassword = "sample-pass"
        XCTAssertEqual(fresh.keepingCredentials(of: saved), saved)
        fresh.socksPort += 1
        XCTAssertEqual(fresh.keepingCredentials(of: saved), fresh)
        fresh.socksPort = saved.socksPort
        fresh.socksServer = "other.example"
        XCTAssertEqual(fresh.keepingCredentials(of: saved), fresh)
    }

    func testConnectionLogsUseOnlyCurrentTransaction() throws {
        for cmd in [ProviderDiagnosticsCommand.connectionLog, .stopConnectionLog] {
            let request = ProviderDiagnosticsRequest(cmd: cmd, transactionID: "tx-1")
            XCTAssertEqual(try ProviderDiagnosticsCodec.decodeRequest(
                ProviderDiagnosticsCodec.encodeRequest(request)), request)
            let extra = ProviderDiagnosticsRequest(cmd: cmd, transactionID: "tx-1", host: "example.org")
            XCTAssertThrowsError(try ProviderDiagnosticsCodec.decodeRequest(
                ProviderDiagnosticsCodec.encodeRequest(extra)))
        }
        let row = ProviderConnectionEntry(id: 1, at: 1000, host: "proxy.example", port: 443,
            network: "TCP", rule: 2, ruleSet: nil, outbound: "direct", result: "connected", milliseconds: 32)
        let response = ProviderDiagnosticsResponse.success(
            transactionID: "tx-1", data: ProviderDiagnosticsData(connections: [row]))
        XCTAssertEqual(try ProviderDiagnosticsCodec.decodeResponse(
            ProviderDiagnosticsCodec.encodeResponse(response)).data?.connections, [row])
    }
}

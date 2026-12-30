// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishEngine

/// Whether an address someone typed answers as a Satellite.
@MainActor
final class SatelliteCustomProbeServiceTests: XCTestCase {

    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    /// The search for an address gives up after 800 ms by cancelling its probes; a name nobody
    /// answers for keeps `getaddrinfo` for many seconds more.
    func testAProbeThatIsCancelledDoesNotWaitForItsName() async {
        let asked = expectation(description: "the name was looked up")
        let answered = DispatchSemaphore(value: 0)
        let service = SatelliteCustomProbeService { _ in
            asked.fulfill()
            answered.wait()
            return "10.0.0.5"
        }
        let transport = StubHTTPTransport { StubHTTPTransport.json(200, "{}", for: $0) }
        let manager = WifiConnectionManager(store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()))
        manager.http = HTTPClient(transport: transport)
        service.manager = manager

        let probe = Task { await service.isSatelliteReachable(host: "nowhere.local", controlPort: 9443) }
        await fulfillment(of: [asked], timeout: 5)
        probe.cancel()
        let reachable = await probe.value
        XCTAssertFalse(reachable, "it ended with the lookup still waiting")
        XCTAssertEqual(transport.recorded.count, 0)
        answered.signal()
    }

    func testANamedPcIsAskedAtTheAddressBehindItsName() async {
        let service = SatelliteCustomProbeService { name in name == "den.local" ? "10.0.0.5" : nil }
        let transport = StubHTTPTransport { StubHTTPTransport.json(200, "{}", for: $0) }
        let manager = WifiConnectionManager(store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()))
        manager.http = HTTPClient(transport: transport)
        service.manager = manager
        let den = await service.isSatelliteReachable(host: "den.local", controlPort: 9443)
        let nobody = await service.isSatelliteReachable(host: "nobody.local", controlPort: 9443)
        XCTAssertTrue(den)
        XCTAssertFalse(nobody)
        XCTAssertEqual(transport.recorded.map { $0.url?.host }, ["10.0.0.5"])
    }
}

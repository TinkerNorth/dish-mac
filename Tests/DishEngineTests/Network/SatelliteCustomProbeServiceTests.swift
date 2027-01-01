// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTestSupport
import XCTest
@testable import DishEngine

/// Whether an address someone typed answers as a Satellite.
@MainActor
final class SatelliteCustomProbeServiceTests: XCTestCase {

    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
    }

    /// The search for an address gives up after 800 ms by cancelling its probes; a name nobody
    /// answers for keeps `getaddrinfo` for many seconds more.
    func testAProbeThatIsCancelledDoesNotWaitForItsName() async {
        let asked = expectation(description: "the name was looked up")
        let answered = DispatchSemaphore(value: 0)
        let service = SatelliteCustomProbeService { _ in
            asked.fulfill()
            _ = answered.wait(timeout: .now() + 5)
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

    func testAnEditedAddressKeepsWhatIsKnownOfThePairing() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        for server in [DiscoveredServer(ip: "192.0.2.10", machineId: "den"), DiscoveredServer(ip: "192.0.2.11")] {
            for (gap, kept) in [(PairingGap.refused, PairingGap.refused), (.noKey(answered: false), .noKey(answered: true))] {
                let manager = WifiConnectionManager(store: ConnectionStore(defaults: makeDefaults(), keyStore: InMemoryKeyStore()))
                manager.store.remember(server)
                manager.notePairingGap(gap, for: server.id)
                let edit = await manager.editRememberedAddress(
                    connectionId: server.id,
                    host: "127.0.0.1",
                    controlPort: Int(ports.rest),
                    udpPort: Int(ports.udp),
                    isIpv6: false
                )
                let id = try XCTUnwrap(edit.migratedId)
                XCTAssertEqual(manager.pairingGaps, [id: kept])
                manager.disconnect(id: id)
            }
        }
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

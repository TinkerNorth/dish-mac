// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Network
import XCTest
@testable import DishEngine

/// The Bonjour browse's promise beyond what it found: the address it hands
/// back is the IPv4 one even when the host also answers over IPv6. The round
/// trip stands up a dual-stack host on this Mac's mDNS daemon and resolves it
/// through `BonjourScan`; a Mac whose daemon never confirms it skips.
final class BonjourScanTests: XCTestCase {

    func testTheResolvingConnectionAsksForIPv4Only() {
        let params = BonjourScan.resolveParameters()
        let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options
        XCTAssertEqual(ip?.version, .v4)
    }

    private let nobody = NWEndpoint.service(name: "nobody", type: "_dish-unwanted._udp", domain: "local.", interface: nil)

    func testAResolveItsCallerNoLongerWantsReportsBeforeTheDeadline() throws {
        try requireLiveNetwork()
        let reported = expectation(description: "the cancel reported")
        let started = ContinuousClock.now
        BonjourScan.resolveServiceEndpoint(
            nobody,
            register: { _ in false },
            completion: { _, ip, _ in
                XCTAssertNil(ip)
                reported.fulfill()
            }
        )
        wait(for: [reported], timeout: 10)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(BonjourScan.resolveTimeoutMs))
    }

    /// Registering waits for the scan's lock. That time is not the host's, and no report overtakes it.
    func testTheDeadlineStartsOnceTheResolveIsRegistered() throws {
        try requireLiveNetwork()
        let reported = expectation(description: "the deadline reported")
        let registered = TestLockedBox<ContinuousClock.Instant?>(nil)
        let answered = TestLockedBox<Duration?>(nil)
        BonjourScan.resolveServiceEndpoint(
            nobody,
            timeoutMs: 100,
            register: { _ in
                Thread.sleep(forTimeInterval: 0.15)
                registered.set(.now)
                return true
            },
            completion: { _, _, _ in
                answered.set(registered.get().map { $0.duration(to: .now) })
                reported.fulfill()
            }
        )
        wait(for: [reported], timeout: 10)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(answered.get(), "reported before it was registered"), .milliseconds(100))
    }

    func testADualStackHostIsHandedBackByItsIPv4Address() async throws {
        try requireLiveNetwork()
        let host = try ProxiedDualStackHost()
        defer { host.stop() }
        guard await host.advertised(within: 5) else { throw XCTSkip("the mDNS daemon did not confirm the proxied host") }

        let outcome = await BonjourScan.discover(serviceType: host.serviceType, txtKeys: [], timeoutMs: 4000) { name, address, _ in
            (id: name, found: address)
        }

        if outcome.localNetworkDenied {
            throw XCTSkip("macOS refuses this process the local network")
        }
        XCTAssertEqual(
            outcome.found,
            [ProxiedDualStackHost.ipv4],
            "a resolver that takes whichever address answers first lands on \(ProxiedDualStackHost.ipv6) and is dropped"
        )
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// How a satellite's row stands: what its session says, else what is missing for one and whether the PC is there.
@MainActor
final class SatelliteLinkTests: XCTestCase {

    private let den = DiscoveredServer(name: "Den", ip: "192.0.2.42", udpPort: 9876)
    private let loft = DiscoveredServer(name: "Loft", ip: "192.0.2.43", udpPort: 9876)
    private var defaults: UserDefaults!
    private var wifi: WifiConnectionManager!

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
        wifi = start()
        wifi.store.remember(den)
        wifi.store.remember(loft)
    }

    /// Dish as it starts over what is stored.
    private func start() -> WifiConnectionManager {
        WifiConnectionManager(store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()))
    }

    func testOnlyARefusalNeedsPairingAndAMissingKeyIsFoundOrOffline() {
        let table: [(gap: PairingGap?, discovered: Bool, link: LinkState)] = [
            (nil, false, .saved),
            (nil, true, .ready),
            (.refused, false, .stale),
            (.refused, true, .stale),
            (.noKey(answered: false), false, .saved),
            (.noKey(answered: false), true, .found),
            (.noKey(answered: true), false, .found),
            (.noKey(answered: true), true, .found)
        ]
        let sessions: [(SessionState, LinkState)] = [
            (.live, .connected), (.linking, .connecting), (.faltering, .unstable), (.stale, .unstable)
        ]
        for (gap, discovered, link) in table {
            for resting in [nil, SessionState.idle] {
                XCTAssertEqual(satelliteLink(session: resting, gap: gap, discovered: discovered), link, "\(gap as Any), \(discovered)")
            }
            for (session, live) in sessions {
                XCTAssertEqual(satelliteLink(session: session, gap: gap, discovered: discovered), live, "a session speaks for itself")
            }
        }
    }

    // MARK: - What the manager keeps of it

    func testAGapIsKeptPerPcUntilItIsPairedOrForgotten() {
        wifi.clearPairingGap(den.id)
        XCTAssertEqual(wifi.pairingGaps, [:])
        wifi.notePairingGap(.refused, for: den.id)
        wifi.notePairingGap(.noKey(answered: false), for: loft.id)
        XCTAssertEqual(wifi.pairingGaps, [den.id: .refused, loft.id: .noKey(answered: false)])
        wifi.clearPairingGap(den.id)
        XCTAssertEqual(wifi.pairingGaps, [loft.id: .noKey(answered: false)])
        wifi.forget(id: loft.id)
        XCTAssertEqual(wifi.pairingGaps, [:])
    }

    /// A key that is missing is looked for anew; a refusal took the key with it, so only the record tells.
    func testTheNextStartKnowsARefusalAtOnce() {
        wifi.notePairingGap(.refused, for: den.id)
        wifi.notePairingGap(.noKey(answered: true), for: loft.id)
        let next = start()
        XCTAssertEqual(next.pairingGaps, [den.id: .refused])
        let hub = ConnectionHub(wifi: next, store: next.store, ticker: ManualTicker())
        XCTAssertEqual(hub.summary(den.id)?.live, .stale)
        next.clearPairingGap(den.id)
        XCTAssertEqual(hub.summary(den.id)?.live, .saved)
        XCTAssertEqual(start().pairingGaps, [:], "paired again, for good")
    }

    func testARefusalOutlivesTheKeyItCost() {
        wifi.notePairingGap(.noKey(answered: true), for: den.id)
        wifi.notePairingGap(.refused, for: den.id)
        wifi.notePairingGap(.noKey(answered: true), for: den.id)
        XCTAssertEqual(wifi.pairingGaps, [den.id: .refused])
    }

    func testAnAnswerCountsUntilAScanLosesThePc() {
        wifi.notePairingGap(.noKey(answered: true), for: den.id)
        wifi.publishScan([loft])
        XCTAssertEqual(wifi.pairingGaps, [den.id: .noKey(answered: true)], "no scan ever reached it")
        wifi.publishScan([den, loft])
        wifi.publishScan([loft])
        XCTAssertEqual(wifi.pairingGaps, [den.id: .noKey(answered: false)])
    }

    func testAChangeIsPublishedOnce() {
        var seen: [[String: PairingGap]] = []
        let watch = wifi.pairingGapsPublisher.sink { seen.append($0) }
        for _ in 1 ... 2 {
            wifi.notePairingGap(.refused, for: den.id)
        }
        for _ in 1 ... 2 {
            wifi.clearPairingGap(den.id)
        }
        watch.cancel()
        XCTAssertEqual(seen, [[:], [den.id: .refused], [:]])
    }

    // MARK: - On the row

    /// A press of Pair and its end change the chip, and not what this Mac holds of the PC.
    func testTheRowFollowsEveryChange() {
        wifi.pairing = PairingClient(transport: StubHTTPTransport.nobody)
        let hub = ConnectionHub(wifi: wifi, store: wifi.store, ticker: ManualTicker())
        let press = { self.wifi.connect(to: self.den, intent: .userInitiated) }
        let cancel = { self.wifi.disconnect(id: self.den.id) }
        let steps: [(change: () -> Void, live: LinkState, record: PairingRecord)] = [
            ({}, .saved, .paired),
            ({ self.wifi.notePairingGap(.noKey(answered: false), for: self.den.id) }, .saved, .unpaired),
            ({ self.wifi.notePairingGap(.noKey(answered: true), for: self.den.id) }, .found, .unpaired),
            (press, .connecting, .unpaired),
            (cancel, .found, .unpaired),
            ({ self.wifi.notePairingGap(.refused, for: self.den.id) }, .stale, .refused),
            (press, .connecting, .refused),
            (cancel, .stale, .refused),
            ({ self.wifi.clearPairingGap(self.den.id) }, .saved, .paired),
            ({ self.wifi.publishScan([self.den]) }, .ready, .paired)
        ]
        for (index, step) in steps.enumerated() {
            step.change()
            XCTAssertEqual(hub.summary(den.id)?.live, step.live, "step \(index)")
            XCTAssertEqual(hub.summary(den.id)?.record, step.record, "step \(index)")
        }
    }
}

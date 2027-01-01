// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// One row for one PC, whatever it answers to.
final class ConnectionSummaryMergerTests: XCTestCase {

    private func satellite(
        _ live: LinkState,
        _ record: PairingRecord,
        preferred: HostProtocolKind? = nil
    ) -> ConnectionSummary {
        ConnectionSummary(
            id: "mid:pc-1",
            name: "Den PC",
            address: "192.168.1.20",
            udpPort: 9876,
            live: live,
            boundSlotId: nil,
            availableProtocols: [.satellite],
            macAddress: "AA:BB:CC:DD:EE:FF",
            preferredProtocol: preferred,
            record: record
        )
    }

    private func apollo(
        _ live: LinkState = .ready,
        _ record: PairingRecord = .paired,
        preferred: HostProtocolKind? = nil
    ) -> ConnectionSummary {
        ConnectionSummary(
            id: "moonlight:192.168.1.20",
            name: "Den PC",
            address: "192.168.1.20",
            live: live,
            boundSlotId: nil,
            kind: .moonlight,
            availableProtocols: [.moonlight],
            vendor: .apollo,
            macAddress: "AA:BB:CC:DD:EE:FF",
            preferredProtocol: preferred,
            record: record
        )
    }

    func testOnePcIsOneRowThatNamesEveryProtocol() {
        let merged = ConnectionSummaryMerger.deduplicateSummaries([satellite(.connected, .paired), apollo()])
        XCTAssertEqual(merged.map(\.id), ["mid:pc-1"])
        XCTAssertEqual(merged.first?.availableProtocols, [.satellite, .moonlight])
        XCTAssertEqual(merged.first?.alternateIds, ["moonlight:192.168.1.20"])
    }

    /// R2: A paired Moonlight row wins over an unpaired or refused Satellite row on the same PC,
    /// while an unpaired remembered row still beats one only a scan knows.
    func testPairedMoonlightBeatsUnpairedOrRefusedSatelliteAndRememberedBeatsScannedOnly() {
        let kept = { (sat: ConnectionSummary, moon: ConnectionSummary) in
            ConnectionSummaryMerger.deduplicateSummaries([moon, sat]).map(\.id)
        }
        XCTAssertEqual(kept(satellite(.found, .unpaired), apollo(.ready, .paired)), ["moonlight:192.168.1.20"])
        XCTAssertEqual(kept(satellite(.stale, .refused), apollo(.ready, .paired)), ["moonlight:192.168.1.20"])
        XCTAssertEqual(kept(satellite(.found, .none), apollo(.ready, .paired)), ["moonlight:192.168.1.20"])
        XCTAssertEqual(kept(satellite(.found, .unpaired), apollo(.found, .none)), ["mid:pc-1"])
        XCTAssertEqual(kept(satellite(.found, .unpaired), apollo(.found, .unpaired)), ["mid:pc-1"])
        XCTAssertEqual(kept(satellite(.ready, .paired), apollo(.ready, .paired)), ["mid:pc-1"])
    }

    /// MAC-24: Picking Moonlight stored on the Satellite row selects Moonlight for the unified PC,
    /// preserves the user's `preferredProtocol`, and records `alternateIds`.
    func testPreferredProtocolStoredOnSatelliteRowPromotesMoonlightAndSurvivesOnWinner() {
        let merged = ConnectionSummaryMerger.deduplicateSummaries([
            satellite(.ready, .paired, preferred: .moonlight),
            apollo(.ready, .paired, preferred: nil)
        ])
        XCTAssertEqual(merged.map(\.id), ["moonlight:192.168.1.20"])
        XCTAssertEqual(merged.first?.preferredProtocol, .moonlight)
        XCTAssertEqual(merged.first?.availableProtocols, [.satellite, .moonlight])
        XCTAssertEqual(merged.first?.alternateIds, ["mid:pc-1"])
    }

    /// MAC-24 end-to-end through `AppContainer` + `WakeOnLanCoordinator`: switching to Moonlight
    /// and switching back to Auto updates every member ID of that physical PC cleanly.
    @MainActor
    func testSwitchingPreferredProtocolToMoonlightAndBackToAutoUpdatesUnifiedPc() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let moonStore = MoonlightHostStore(defaults: defaults)
        let sat = DiscoveredServer(
            name: "Den PC",
            ip: "192.168.1.20",
            udpPort: 9876,
            machineId: "pc-1",
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        let moon = MoonlightHost(
            name: "Den PC",
            address: "192.168.1.20",
            uniqueId: "ml-1",
            vendor: .apollo,
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        store.remember(sat)
        moonStore.put(RememberedMoonlightHost(host: moon, paired: true))
        let moonlight = MoonlightConnectionManager(
            store: moonStore,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let container = AppContainer(
            store: store,
            defaults: defaults,
            moonlight: moonlight,
            ticker: ManualTicker()
        )
        defer { container.shutdown() }
        XCTAssertEqual(container.connections.connections.map(\.id), [sat.id])

        let toMoon = container.connections.setPreferredProtocol(.moonlight, for: sat.id)
        XCTAssertEqual(toMoon, moon.id)
        XCTAssertEqual(container.connections.connections.map(\.id), [moon.id])
        XCTAssertEqual(container.connections.connections.first?.preferredProtocol, .moonlight)
        XCTAssertEqual(container.connections.connections.first?.alternateIds, [sat.id])

        let backToAuto = container.connections.setPreferredProtocol(nil, for: moon.id)
        XCTAssertEqual(backToAuto, sat.id)
        XCTAssertEqual(container.connections.connections.map(\.id), [sat.id])
        XCTAssertNil(container.connections.connections.first?.preferredProtocol)
    }
}

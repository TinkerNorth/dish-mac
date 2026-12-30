// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Diagnostics facts against the fake satellite: a resting row, a live
// session's negotiation, epoch, bitmap, backend, heartbeats and grant, the
// bound slot's side of the wire, and the source that composes them.

import Combine
import DishCore
import DishKernelProbes
import XCTest
@testable import DishEngine

@MainActor
final class SessionFactsLiveTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!
    private var hub: ConnectionHub!

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        manager = WifiConnectionManager(store: store)
        hub = ConnectionHub(wifi: manager, store: store, ticker: ManualTicker())
        let keyHex = String(repeating: "1f", count: 32)
        satellite.pairingKeyHex = keyHex
        store.setSharedKey(keyHex, for: server.id)
    }

    override func tearDown() async throws {
        for id in manager.connections.keys {
            manager.disconnect(id: id)
        }
        satellite.stop()
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    private var server: DiscoveredServer {
        DiscoveredServer(
            name: "Fake",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
    }

    private func waitUntil(timeout: TimeInterval = 8, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return predicate()
    }

    private func bindAndGoLive() async throws -> WifiConnection {
        let conn = WifiConnection(id: server.id, server: server)
        manager.register(conn)
        hub.bind(
            slotId: "slot-a",
            connectionId: server.id,
            capabilities: ControllerCapabilities(hasMotion: true, hasRumble: true),
            family: .dualSense
        )
        manager.connect(to: server)
        let acked = await waitUntil { conn.state == .live && conn.lastHeartbeatAck != nil }
        XCTAssertTrue(acked, "the session must go live and hear its first enriched ack")
        return conn
    }

    func testARestingConnectionReadsAsNoSession() {
        let conn = WifiConnection(id: server.id, server: server)
        let facts = hostSessionFacts(of: conn)
        XCTAssertFalse(facts.live)
        XCTAssertEqual(facts.appliedEpoch, -1)
        XCTAssertNil(facts.hostEpoch)
        XCTAssertNil(facts.hostBitmap)
        XCTAssertNil(facts.backendAvailable)
        XCTAssertEqual(facts.missedAcks, 0)
        XCTAssertEqual(facts.latency.samples, 0)
        XCTAssertNil(slotWireFacts(of: conn, slotId: "slot-a"), "no descriptor without a bound slot")
        XCTAssertEqual(HostSessionFacts.resting(id: "x").offeredProtocol, ProtocolConstants.protocolVersion)
    }

    func testALiveSessionTellsItsWholeStory() async throws {
        let conn = try await bindAndGoLive()
        let facts = hostSessionFacts(of: conn)
        XCTAssertTrue(facts.live)
        XCTAssertEqual(facts.settledProtocol, ProtocolConstants.protocolVersion)
        XCTAssertEqual(facts.offeredProtocol, ProtocolConstants.protocolVersion)
        XCTAssertEqual(facts.compat, .current)
        XCTAssertEqual(epochAgreement(hostEpoch: facts.hostEpoch, appliedEpoch: facts.appliedEpoch), .inStep)
        XCTAssertEqual(facts.confirmedBitmap, 1)
        XCTAssertEqual(bitmapAgreement(hostBitmap: facts.hostBitmap, confirmedBitmap: facts.confirmedBitmap), .inStep)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, true)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .available
        )
        XCTAssertEqual(facts.activeControllers, 1)
        XCTAssertEqual(facts.missedAcks, 0)
        XCTAssertFalse(facts.mouseControlGranted, "the fake grants no mouse control")
        XCTAssertEqual(facts.latency.capacity, LatencyWindow.capacity)
    }

    func testTheBoundSlotsWireFactsReadTheDescriptorAndTheAck() async throws {
        let conn = try await bindAndGoLive()
        let wire = try XCTUnwrap(slotWireFacts(of: conn, slotId: "slot-a"))
        XCTAssertEqual(wire.controllerIndex, 0)
        XCTAssertEqual(wire.type, 2, "the DualSense type from the catalog")
        XCTAssertEqual(advertisedCaps(wire.caps), [.analogTriggers, .rumble, .motion])
        XCTAssertEqual(wire.touchpad, .off, "no touchpad on this pad")
        XCTAssertTrue(wire.confirmed)
        XCTAssertEqual(wire.streaming, .yes)
    }

    func testTheSourceComposesHostsAndPadsAndTicksWhileStarted() async throws {
        _ = try await bindAndGoLive()
        let ticker = ManualTicker()
        let source = DiagnosticsSource(wifi: manager, hub: hub, ticker: ticker)
        var slots: [ControllerSlot] = []
        source.useSlots { slots }
        source
            .useAudio { slotId in
                PadAudioDiagnostics(route: nil, state: nil, counters: AudioCounters(micSent: slotId == "slot-a" ? 1 : 0))
            }
        source.refresh()
        XCTAssertEqual(source.state.hosts.count, 1)
        XCTAssertEqual(source.state.hosts.first?.summary.live, .connected)
        XCTAssertTrue(source.state.hosts.first?.facts.live ?? false)
        XCTAssertEqual(source.state.hosts.first?.facts.audio, HostAudioVerdict.none, "the fake grants no controller audio by default")
        XCTAssertEqual(source.state.pads, [])

        var slot = ControllerSlot(id: "slot-a", name: "DualSense")
        slot.boundConnectionId = server.id
        source.start()
        slots = [slot]
        ticker.advance(by: 1)
        XCTAssertEqual(source.state.pads.first?.wire?.confirmed, true, "the tick re-reads the slot list and the wire")
        XCTAssertEqual(source.state.pads.first?.audio?.counters?.micSent, 1, "and each pad's audio by its id")
        source.stop()
        slots = []
        ticker.advance(by: 2)
        XCTAssertEqual(source.state.pads.count, 1, "a stopped source no longer ticks")
    }

    func testARememberedSatelliteWithoutAConnectionRestsInTheSnapshot() async {
        store.remember(server)
        manager.markStale(server.id)
        let listed = await waitUntil { self.hub.connections.first?.id == self.server.id }
        XCTAssertTrue(listed, "the remembered row reaches the hub")
        let source = DiagnosticsSource(wifi: manager, hub: hub, ticker: ManualTicker())
        source.refresh()
        let host = source.state.hosts.first
        XCTAssertEqual(host?.summary.id, server.id)
        XCTAssertEqual(host?.facts, HostSessionFacts.resting(id: server.id))
    }
}

extension SessionFactsLiveTests {

    private func connectIdleAndWaitForAck() async throws -> WifiConnection {
        let conn = WifiConnection(id: server.id, server: server)
        manager.register(conn)
        manager.connect(to: server)
        let acked = await waitUntil { conn.state == .live && conn.lastHeartbeatAck != nil }
        XCTAssertTrue(acked, "the idle session must go live and hear its first enriched ack")
        return conn
    }

    func testHealthyIdleBusReadsIdleNotUnavailableAndPreservesRawBundleAck() async throws {
        satellite.ackBackendAvailableOverride = false
        let conn = try await connectIdleAndWaitForAck()
        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.backendAvailable, false, "raw wire ack reports idle closed bus")
        XCTAssertEqual(facts.activeControllers, 0)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, true)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .idle
        )
        XCTAssertFalse(conn.backendUnavailable)
        XCTAssertEqual(hub.connections.first { $0.id == server.id }?.backendUnavailable, false)
        let bundle = try XCTUnwrap(manager.sessionFacts(server.id, records: [:]))
        XCTAssertEqual(bundle.ack?.backendAvailable, false, "BundleSessionFacts preserves raw wire ack byte")
        XCTAssertEqual(bundle.ack?.activeCount, 0)
    }

    func testMacOSStubBackendReportsUnavailableWhileIdle() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.capabilitiesJSONOverride = """
        {"protocolVersion":5,"serverVersion":"1.6.0","maxControllers":16,\
        "backend":{"id":"none","supported":false,"available":false,"errorCode":null}}
        """
        let conn = try await connectIdleAndWaitForAck()
        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, false)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(conn.backendUnavailable)
        let flagged = await waitUntil { self.hub.connections.first { $0.id == self.server.id }?.backendUnavailable == true }
        XCTAssertTrue(flagged)
    }

    func testMissingDriverBackendReportsUnavailableWhileIdle() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.capabilitiesJSONOverride = """
        {"protocolVersion":5,"serverVersion":"1.6.0","maxControllers":16,\
        "backend":{"id":"vigembus","supported":true,"available":false,"errorCode":"DRIVER_MISSING"}}
        """
        let conn = try await connectIdleAndWaitForAck()
        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, false)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(conn.backendUnavailable)
        let flagged = await waitUntil { self.hub.connections.first { $0.id == self.server.id }?.backendUnavailable == true }
        XCTAssertTrue(flagged)
    }

    func testLegacySatelliteIdleBusReadsIdleNotUnavailable() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.capabilitiesJSONOverride = #"{"serverVersion":"1.2.0"}"#
        let conn = try await connectIdleAndWaitForAck()
        let facts = hostSessionFacts(of: conn)
        XCTAssertNil(facts.capabilitiesBackendAvailable)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .idle
        )
        XCTAssertFalse(conn.backendUnavailable)
    }

    func testLiveBusCrashWithActiveControllerMarksBackendUnavailable() async throws {
        let conn = try await bindAndGoLive()
        XCTAssertFalse(conn.backendUnavailable)
        satellite.ackBackendAvailableOverride = false
        let crashed = await waitUntil { conn.lastHeartbeatAck?.backendAvailable == false }
        XCTAssertTrue(crashed)
        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.activeControllers, 1)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(conn.backendUnavailable)
        let flagged = await waitUntil { self.hub.connections.first { $0.id == self.server.id }?.backendUnavailable == true }
        XCTAssertTrue(flagged)
    }

    func testApplyBackendUnavailableDenialMarksConnectionUnavailable() async throws {
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        satellite.ackBackendAvailableOverride = false
        let conn = try await bindAndGoLive()
        let facts = hostSessionFacts(of: conn)
        XCTAssertEqual(facts.capabilitiesBackendAvailable, false)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .unavailable
        )
        XCTAssertTrue(conn.backendUnavailable)
    }

    func testReconnectWithUnreachableCapabilitiesDoesNotReviveStaleUnavailable() async throws {
        // Session 1 caches explicit unavailable capabilities on manager.capabilities[id].
        satellite.ackBackendAvailableOverride = false
        satellite.capabilitiesJSONOverride = """
        {"protocolVersion":5,"serverVersion":"1.6.0","maxControllers":16,\
        "backend":{"id":"vigembus","supported":true,"available":false,"errorCode":"DRIVER_MISSING"}}
        """
        let conn = try await connectIdleAndWaitForAck()
        let flagged = await waitUntil { self.hub.connections.first { $0.id == self.server.id }?.backendUnavailable == true }
        XCTAssertTrue(flagged)
        XCTAssertEqual(manager.capabilities[server.id]?.capabilitiesBackendAvailable, false)

        // Disconnect clears session state while manager.capabilities retains the earlier entry.
        manager.disconnect(id: server.id)
        let closed = await waitUntil { self.satellite.lastTokenHex == nil && conn.state == .idle }
        XCTAssertTrue(closed)
        XCTAssertNil(conn.capabilitiesBackendAvailable)
        XCTAssertEqual(manager.capabilities[server.id]?.capabilitiesBackendAvailable, false)

        // Session 2 reconnects while GET /api/server/capabilities fails: ConnectionHub must NOT
        // revive Session 1's stale unavailable verdict.
        satellite.failCapabilities = true
        manager.connect(to: server)
        let reacked = await waitUntil { conn.state == .live && conn.lastHeartbeatAck != nil }
        XCTAssertTrue(reacked)
        let facts = hostSessionFacts(of: conn)
        XCTAssertNil(facts.capabilitiesBackendAvailable)
        XCTAssertEqual(
            hostBackendOf(
                ackBackendAvailable: facts.backendAvailable,
                activeControllers: facts.activeControllers,
                capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable
            ),
            .idle
        )
        XCTAssertFalse(conn.backendUnavailable)
        XCTAssertEqual(hub.connections.first { $0.id == server.id }?.backendUnavailable, false)
    }

    func testLiveControllerApplyImmediatelyHealsProbedAndApplyBackendUnavailable() async throws {
        satellite.ackBackendAvailableOverride = false
        satellite.capabilitiesJSONOverride = """
        {"protocolVersion":5,"serverVersion":"1.6.0","maxControllers":16,\
        "backend":{"id":"vigembus","supported":true,"available":false,"errorCode":"DRIVER_MISSING"}}
        """
        let conn = try await connectIdleAndWaitForAck()
        XCTAssertEqual(conn.probedBackendAvailable, false)
        XCTAssertTrue(conn.backendUnavailable)

        // Also record a .backendUnavailable apply denial while live.
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        hub.bind(slotId: "slot-denied", connectionId: server.id, capabilities: .none, family: .xbox)
        let denied = await waitUntil { conn.backendApplyUnavailable }
        XCTAssertTrue(denied)
        XCTAssertEqual(conn.probedBackendAvailable, false)

        // Driver is now installed, but GET /api/server/capabilities is failing: a live controller
        // apply succeeding must immediately heal BOTH backendApplyUnavailable and probedBackendAvailable.
        satellite.controllerApplyFailure = nil
        satellite.failCapabilities = true
        satellite.ackBackendAvailableOverride = true
        hub.bind(slotId: "slot-healed", connectionId: server.id, capabilities: .none, family: .xbox)
        let applied = await waitUntil { conn.isSlotApplied("slot-healed") }
        XCTAssertTrue(applied)
        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
        XCTAssertFalse(conn.backendUnavailable)
        let cleared = await waitUntil { self.hub.connections.first { $0.id == self.server.id }?.backendUnavailable == false }
        XCTAssertTrue(cleared)
    }

    func testRecordSlotOutcomeLiveImmediatelyHealsWithoutWaitingForCapabilitiesOrAck() throws {
        let conn = WifiConnection(id: server.id, server: server)
        manager.register(conn)
        conn.markConnecting()
        conn.setCapabilitiesBackendAvailable(false)
        conn.markBackendApplyUnavailable()
        XCTAssertTrue(conn.backendUnavailable)

        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none, family: .xbox)
        var ok = ControllerApplyDto()
        ok.ctrlIdx = 0
        ok.result = "ok"
        ok.resultCode = .ok
        manager.recordSlotOutcome(ok, index: 0, conn: conn)

        XCTAssertFalse(conn.backendApplyUnavailable)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertEqual(conn.capabilitiesBackendAvailable, true)
        XCTAssertFalse(conn.backendUnavailable)

        // A stale probe returning available: false while a slot is applied live must not regress it.
        var stale = ServerCapabilitiesDTO()
        stale.backendId = "vigembus"
        stale.backendAvailable = false
        stale.reachable = true
        try manager.cacheCapabilities(stale, for: server.id, session: XCTUnwrap(conn.localSessionId))
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertFalse(conn.backendUnavailable)
    }

    func testSessionBackendUsesOnlyCurrentSlotsAndDenialTakesPrecedence() {
        let conn = manager.pooledConnection(for: server)
        conn.markConnecting()
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none)
        conn.attachSlot("slot-b", controllerType: 0, capabilities: .none)
        let slots = manager.submittedSlots(on: conn)
        var denial = ControllerApplyDto()
        denial.ctrlIdx = 0
        denial.resultCode = .backendUnavailable
        var success = ControllerApplyDto()
        success.ctrlIdx = 1
        success.resultCode = .ok

        manager.recordSessionBackend([denial, success], sent: slots, conn: conn)
        XCTAssertTrue(conn.backendUnavailable)
        manager.recordSessionBackend([], sent: slots, conn: conn)
        XCTAssertTrue(conn.backendUnavailable)

        conn.detachSlot("slot-a")
        manager.recordSessionBackend([success, denial], sent: slots, conn: conn)
        XCTAssertFalse(conn.backendUnavailable)
    }

    func testLateCapabilitiesReplyAfterDisconnectOrSessionSwapCannotPoisonConnection() async throws {
        let conn = try await connectIdleAndWaitForAck()
        let oldSessionId = try XCTUnwrap(conn.connectionId)
        let oldSession = try XCTUnwrap(conn.localSessionId)
        let oldClient = try XCTUnwrap(conn.client)
        var lateUnavailable = ServerCapabilitiesDTO()
        lateUnavailable.backendId = "vigembus"
        lateUnavailable.backendAvailable = false
        lateUnavailable.reachable = true

        // 1. After disconnect, a late reply from the old session must not poison the idle connection.
        manager.disconnect(id: server.id)
        let closed = await waitUntil { self.satellite.lastTokenHex == nil && conn.state == .idle }
        XCTAssertTrue(closed)
        manager.cacheCapabilities(lateUnavailable, for: server.id, session: oldSession)
        XCTAssertNil(conn.probedBackendAvailable)
        XCTAssertFalse(conn.backendUnavailable)

        // 2. After reconnecting (even reusing the same connectionId with a fresh SatelliteClient),
        //    a late reply from the prior session must be ignored.
        manager.connect(to: server)
        let reacked = await waitUntil { conn.state == .live && conn.lastHeartbeatAck != nil }
        XCTAssertTrue(reacked)
        XCTAssertEqual(conn.connectionId, oldSessionId)
        XCTAssertTrue(conn.client !== oldClient)
        XCTAssertNotEqual(conn.localSessionId, oldSession)
        manager.cacheCapabilities(lateUnavailable, for: server.id, session: oldSession)
        XCTAssertEqual(conn.probedBackendAvailable, true)
        XCTAssertFalse(conn.backendUnavailable)
        XCTAssertEqual(hub.connections.first { $0.id == server.id }?.backendUnavailable, false)

        // 3. Teardown on an idle connection with residual backend state and markConnecting() both reset cleanly.
        let idleConn = WifiConnection(id: "idle-reset", server: server)
        idleConn.setCapabilitiesBackendAvailable(false)
        idleConn.markBackendApplyUnavailable()
        XCTAssertTrue(idleConn.hasBackendState)
        idleConn.markDisconnected()
        XCTAssertNil(idleConn.probedBackendAvailable)
        XCTAssertFalse(idleConn.backendApplyUnavailable)
        XCTAssertFalse(idleConn.backendUnavailable)

        idleConn.setCapabilitiesBackendAvailable(false)
        idleConn.markBackendApplyUnavailable()
        idleConn.markConnecting()
        XCTAssertEqual(idleConn.state, .linking)
        XCTAssertNil(idleConn.probedBackendAvailable)
        XCTAssertFalse(idleConn.backendApplyUnavailable)
        XCTAssertFalse(idleConn.backendUnavailable)
    }
}

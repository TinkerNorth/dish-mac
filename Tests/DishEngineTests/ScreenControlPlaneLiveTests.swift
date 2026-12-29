// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// End-to-end protocol-6 control-plane tests against FakeSatellite:
// `hostFeatures.screen` request/grant/deny, reconcile GET adopting `allowScreen`
// flips without re-PUTting, 4-byte screen-epoch HEARTBEAT + `0x0018 SCREEN_STATE`,
// `/api/screen`, `DELETE /api/screen/apps/{id}`, `/api/screen/targets`, and
// persisted `RememberedScreenGrant`.

import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class ScreenControlPlaneLiveTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        manager = WifiConnectionManager(store: store)
        let keyHex = String(repeating: "2a", count: 32)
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
            name: "ScreenHost",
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

    private func connectAndAwaitLive() async throws -> WifiConnection {
        manager.connect(to: server)
        let live = await waitUntil { self.manager.get(self.server.id)?.state == .live }
        XCTAssertTrue(live)
        return try XCTUnwrap(manager.get(server.id))
    }

    func testScreenGrantFollowsAllowScreenToggleViaReconcileWithoutRePut() async throws {
        satellite.allowScreen = false
        let conn = try await connectAndAwaitLive()

        XCTAssertEqual(conn.settledProtocolVersion, ProtocolConstants.protocolVersion)
        XCTAssertTrue(conn.screenAccess.hostScreenPresent)
        XCTAssertTrue(conn.screenAccess.hostScreenSupported)
        XCTAssertFalse(conn.screenAccess.screenGranted)
        XCTAssertEqual(conn.screenAccess.screenDenyReason, ProtocolConstants.hostDenyDisabledByHost)
        XCTAssertNil(store.screenGrant(for: server.id), "denied PC is not remembered as granted")
        XCTAssertEqual(satellite.sessionPuts.count, 1)

        // Operator enables allowScreen -> FakeSatellite bumps session epoch -> reconcile GET adopts grant without re-PUT!
        satellite.allowScreen = true
        let granted = await waitUntil { conn.screenAccess.screenGranted }
        XCTAssertTrue(granted, "reconcile GET must adopt the newly granted screen feature")
        XCTAssertNil(conn.screenAccess.screenDenyReason)
        XCTAssertEqual(satellite.sessionPuts.count, 1, "grant flip must NOT trigger a new session PUT")
        XCTAssertEqual(store.screenGrant(for: server.id)?.granted, true, "granted PC is persisted")
    }

    func testGrantedSessionSendsFourByteScreenEpochHeartbeatAndReceivesScreenStateNotice() async throws {
        satellite.allowScreen = true
        satellite.screenEpoch = 41
        let conn = try await connectAndAwaitLive()
        XCTAssertTrue(conn.screenAccess.screenGranted)

        var noticedEpochs: [UInt32] = []
        conn.session.callbacks.onScreenStateNotice = { noticedEpochs.append($0) }

        // First v6 heartbeat carries 0 != 41 -> satellite answers with 0x0018 SCREEN_STATE(41).
        let receivedInitial = await waitUntil { noticedEpochs.contains(41) }
        XCTAssertTrue(receivedInitial, "heartbeat epoch drift must trigger SCREEN_STATE(41)")

        let heartbeatFrames = satellite.frames.filter { $0.opcode == FakeSatelliteOpcode.heartbeat }
        XCTAssertTrue(heartbeatFrames.contains { $0.detail == .heartbeat(screenEpoch: 0) })

        // Update last read epoch and inject a live SCREEN_STATE push.
        conn.setLastScreenEpoch(41)
        XCTAssertTrue(satellite.injectScreenState(epoch: 42))
        let receivedPush = await waitUntil { noticedEpochs.contains(42) }
        XCTAssertTrue(receivedPush)
    }

    func testScreenRestRoutesRoundTripAndForgetClearsRememberedGrant() async throws {
        satellite.allowScreen = true
        satellite.screenTargetsJSON = """
        {"searching":true,"targets":[{"id":"cast:8f3a","kind":"cast","name":"Living room TV","model":"Chromecast"}]}
        """
        _ = try await connectAndAwaitLive()
        let proof = await manager.proofFor(server.id)
        try await assertScreenStateAndWriteRoutes(proof: proof)

        let targetsReply = await manager.http.getScreenTargets(
            ip: server.ip,
            port: server.httpPort,
            deviceId: manager.deviceId,
            hmacProof: proof
        )
        XCTAssertEqual(targetsReply.httpStatus, 200)
        XCTAssertEqual(targetsReply.response?.searching, true)
        XCTAssertEqual(targetsReply.response?.targets.first?.name, "Living room TV")

        XCTAssertNotNil(store.screenGrant(for: server.id))
        manager.forget(id: server.id)
        XCTAssertNil(store.screenGrant(for: server.id), "forgetting a PC clears its remembered screen grant")
    }

    private func assertScreenStateAndWriteRoutes(proof: String) async throws {
        let getReply = await manager.http.getScreen(
            ip: server.ip,
            port: server.httpPort,
            deviceId: manager.deviceId,
            hmacProof: proof
        )
        XCTAssertEqual(getReply.httpStatus, 200)
        XCTAssertEqual(getReply.state?.apps.count, 2)
        XCTAssertEqual(getReply.state?.apps.first?.kind, .desktop)

        let postReply = await manager.http.postScreen(
            ip: server.ip,
            port: server.httpPort,
            deviceId: manager.deviceId,
            hmacProof: proof,
            delta: ScreenWriteDelta(app: "steamBigPicture")
        )
        XCTAssertEqual(postReply.httpStatus, 200)
        XCTAssertEqual(satellite.screenPosts.last?["app"] as? String, "steamBigPicture")
        XCTAssertNil(satellite.screenPosts.last?["video"], "sparse delta omits untouched fields")

        let deleteReply = await manager.http.deleteScreenApp(
            ip: server.ip,
            port: server.httpPort,
            appId: "steamBigPicture",
            deviceId: manager.deviceId,
            hmacProof: proof
        )
        XCTAssertEqual(deleteReply.httpStatus, 200)
        XCTAssertEqual(satellite.screenDeletes, ["steamBigPicture"])
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import DishTestSupport
import Foundation
import XCTest
@testable import DishCore
@testable import DishEngine

/// Waking a PC: one packet, the wait for it to answer, and what was asked for meanwhile, on a clock
/// and a ticker the test moves.
@MainActor
final class WakeOnLanCoordinatorTests: XCTestCase {

    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
    }

    @MainActor
    private struct WakeRig {
        let coordinator: WakeOnLanCoordinator
        let connections: ConnectionsStore
        let wifi: WifiConnectionManager
        let sender: RecordingWakeSender
        let clock: ManualClock
        let ticker: ManualTicker
        /// What the ticker holds while no PC is being woken.
        let timers: Int

        /// The PC as the hub lists it. With no address the poll probes nothing: it only reads this.
        func list(_ live: LinkState, address: String = "") {
            connections.connections = [ConnectionSummary(
                id: "pc-wol",
                name: "Living Room",
                address: address,
                live: live,
                boundSlotId: nil,
                macAddress: "AA:BB:CC:DD:EE:FF"
            )]
        }

        /// Moves the ticker `times` over, each time once the wake waits on it, or is `over`.
        func poll(_ times: Int, every seconds: TimeInterval, over: () -> Bool = { false }) async {
            for _ in 0 ..< times {
                await turn(over)
                ticker.advance(by: seconds)
            }
            await turn(over)
        }

        private func turn(_ over: () -> Bool) async {
            let taken = await waitUntil { ticker.activeCount > timers || over() }
            XCTAssertTrue(taken, "the wake waits on the ticker again")
        }
    }

    private func makeWakeRig() -> WakeRig {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let connections = ConnectionsStore()
        let sender = RecordingWakeSender()
        let coordinator = WakeOnLanCoordinator(
            store: store,
            hub: ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ticker),
            wifi: wifi,
            moonlight: moonlight,
            screen: ScreenCoordinator(wifi: wifi, hardware: .none, restGateway: FakeScreenRestGateway(), clock: clock, ticker: ticker),
            connectionsStore: connections,
            wakeSender: sender,
            clock: clock,
            ticker: ticker
        )
        return WakeRig(
            coordinator: coordinator,
            connections: connections,
            wifi: wifi,
            sender: sender,
            clock: clock,
            ticker: ticker,
            timers: ticker.activeCount
        )
    }

    func testWakeOnLanSendsMagicPacketAndQueuesPendingAppWithoutRealTimers() {
        let rig = makeWakeRig()
        let coordinator = rig.coordinator
        rig.list(.saved, address: "192.168.1.44")

        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(rig.sender.packets.first?.mac, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(rig.sender.packets.first?.ip, "192.168.1.44")
        XCTAssertTrue(rig.connections.wake.wakingIds.contains("pc-wol"))
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "desktop")

        // Second Wake-and-Play press coalesces the pending app without duplicating the UDP packet.
        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "steam-bp")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "steam-bp")

        coordinator.wakeTasks["pc-wol"]?.cancel()
    }

    func testAWakePollsAndWaitsForTheLinkOnTheInjectedTicker() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        var reconnected: [String] = []
        var launched: [String] = []
        rig.coordinator.onReconnect = { reconnected.append($0) }
        rig.coordinator.onLaunchPlayAppNow = { launched.append("\($0) \($1)") }

        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        await rig.poll(2, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, ["pc-wol"], "every poll so far found it asleep")
        rig.list(.connected)
        await rig.poll(1, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, [])
        XCTAssertEqual(reconnected, ["pc-wol"])
        await rig.poll(49, every: 0.2)
        XCTAssertEqual(launched, [], "the app waits for the link")
        await rig.poll(2, every: 0.2) { !launched.isEmpty }
        XCTAssertEqual(launched, ["pc-wol desktop"], "and starts after ten seconds without one")
        rig.coordinator.cancelAll()
    }

    func testAWakeNobodyAnswersShowsStillWaitingAt15sAndFailsAfterNinetyPolls() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        rig.coordinator.wakePc(connectionId: "pc-wol")
        await rig.poll(14, every: 1)
        XCTAssertEqual(rig.connections.wake.stillWaitingIds, [], "still-waiting line stays quiet before 15 s")
        await rig.poll(1, every: 1) { rig.connections.wake.stillWaitingIds.contains("pc-wol") }
        XCTAssertEqual(rig.connections.wake.stillWaitingIds, ["pc-wol"], "D-116: reassures at 15 s")

        await rig.poll(74, every: 1)
        XCTAssertEqual(rig.connections.wake.failedIds, [], "X-14: still waking at 89 s")
        await rig.poll(1, every: 1) { !rig.connections.wake.failedIds.isEmpty }
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        XCTAssertEqual(rig.connections.wake.stillWaitingIds, [])
        rig.coordinator.cancelAll()
    }

    func testCancelWakeStopsPollingClearsStateAndDropsQueuedApp() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        var launched: [String] = []
        rig.coordinator.onLaunchPlayAppNow = { launched.append("\($0) \($1)") }

        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "steam-bp")
        await rig.poll(16, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, ["pc-wol"])
        XCTAssertEqual(rig.connections.wake.stillWaitingIds, ["pc-wol"])

        XCTAssertTrue(rig.coordinator.cancelWake(connectionId: "pc-wol"))
        XCTAssertEqual(rig.connections.wake.wakingIds, [])
        XCTAssertEqual(rig.connections.wake.stillWaitingIds, [])
        XCTAssertEqual(rig.connections.wake.failedIds, [])
        XCTAssertNil(rig.coordinator.pendingWakeAppByConnection["pc-wol"])
        XCTAssertNil(rig.coordinator.wakeTasks["pc-wol"])
        XCTAssertTrue(launched.isEmpty)
        XCTAssertFalse(rig.coordinator.cancelWake(connectionId: "pc-wol"))
    }

    func testLateAnswerAfterNinetySecondTimeoutClearsFailedWithoutLaunchingExpiredApp() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        var launched: [String] = []
        rig.coordinator.onLaunchPlayAppNow = { launched.append("\($0) \($1)") }

        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        await rig.poll(90, every: 1) { !rig.connections.wake.failedIds.isEmpty }
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        XCTAssertNil(rig.coordinator.pendingWakeAppByConnection["pc-wol"])

        // The PC finishes booting after 90 s and answers online.
        rig.list(.ready)
        rig.coordinator.noteConnectionsUpdated(rig.connections.connections)
        XCTAssertEqual(rig.connections.wake.failedIds, [], "D-116: late answer clears Did not wake")
        XCTAssertTrue(launched.isEmpty, "D-116: expired queued app must not auto-launch after timeout")
    }

    /// A PC that is off costs each probe its whole budget, and that is part of the ninety seconds.
    func testWhatASilentPcsProbesCostCountsTowardsTheWait() async {
        let rig = makeWakeRig()
        let transport = StubHTTPTransport { [clock = rig.clock] _ in
            clock.advance(by: Outbound.hostBudget)
            throw URLError(.timedOut)
        }
        rig.wifi.http = HTTPClient(transport: transport)
        rig.list(.saved, address: "192.168.1.44")
        rig.coordinator.wakePc(connectionId: "pc-wol")
        for _ in 1 ... 95 where rig.connections.wake.failedIds.isEmpty {
            await rig.poll(1, every: 1) { !rig.connections.wake.failedIds.isEmpty }
        }
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        XCTAssertEqual(transport.recorded.count, 15, "five seconds and a pause each across 90 s, not ninety rounds")
    }

    func testCancellingInFlightWakeAndImmediatelyRestartingIsNotClobberedByUnwindingTask() async throws {
        let rig = makeWakeRig()
        let transport = GatedHTTPTransport()
        rig.wifi.http = HTTPClient(transport: transport)
        rig.list(.saved, address: "192.168.1.44")

        // Start attempt 1 and wait until its network probe is suspended in flight.
        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "app-1")
        let firstTask = try XCTUnwrap(rig.coordinator.wakeTasks["pc-wol"])
        let enteredFirst = await waitUntil { transport.waitingCount >= 1 }
        XCTAssertTrue(enteredFirst)

        // Cancel attempt 1 and immediately start attempt 2 with a new queued app before attempt 1 unwinds.
        XCTAssertTrue(rig.coordinator.cancelWake(connectionId: "pc-wol"))
        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "app-2")
        let enteredSecond = await waitUntil { transport.waitingCount >= 2 }
        XCTAssertTrue(enteredSecond)

        // Unblock attempt 1's in-flight probe and await full unwind before checking attempt 2's state.
        transport.releaseOne()
        await firstTask.value

        XCTAssertEqual(rig.connections.wake.wakingIds, ["pc-wol"], "unwinding cancelled task must not clear restarted wake")
        XCTAssertNotNil(rig.coordinator.wakeTasks["pc-wol"], "restarted wake task must remain tracked and cancellable")
        XCTAssertEqual(rig.coordinator.pendingWakeAppByConnection["pc-wol"], "app-2", "restarted queued app must survive")
        XCTAssertTrue(rig.connections.wake.failedIds.isEmpty)

        rig.coordinator.cancelAll()
        transport.releaseAll()
    }
}

private final class GatedHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var entered = 0

    var waitingCount: Int {
        lock.withLock { entered }
    }

    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        await withCheckedContinuation { cont in
            lock.withLock {
                entered += 1
                continuations.append(cont)
            }
        }
        throw URLError(.timedOut)
    }

    func releaseOne() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            continuations.isEmpty ? nil : continuations.removeFirst()
        }
        next?.resume()
    }

    func releaseAll() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock {
            defer { continuations.removeAll() }
            return continuations
        }
        all.forEach { $0.resume() }
    }
}

private final class RecordingWakeSender: WakePacketSending, Sendable {
    private let box = TestLockedBox<[(mac: String, ip: String)]>([], name: "test.wake.sender")

    var packets: [(mac: String, ip: String)] {
        box.get()
    }

    @discardableResult
    func sendMagicPacket(macAddress: String, ipAddress: String) -> Bool {
        box.mutate { $0.append((macAddress, ipAddress)) }
        return true
    }
}

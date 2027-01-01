// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// What this Mac learns about its pairing with a PC.
@MainActor
final class SatelliteAuthAndDiagnosticsTests: XCTestCase {

    private let desk = DiscoveredServer(name: "Desk", ip: "10.0.0.5", machineId: "desk")
    private var manager: WifiConnectionManager!

    override func setUp() async throws {
        try await super.setUp()
        manager = WifiConnectionManager(store: ConnectionStore(defaults: makeDefaults(), keyStore: InMemoryKeyStore()))
        manager.http = HTTPClient(transport: StubHTTPTransport { StubHTTPTransport.json(200, "{}", for: $0) })
    }

    func testAPcThisMacHoldsNoKeyForIsAskedWhetherItIsThere() async {
        await manager.authAndDiag.noteMissingKey(for: desk)
        XCTAssertEqual(manager.pairingGaps, [desk.id: .noKey(answered: true)])
        manager.http = HTTPClient(transport: StubHTTPTransport.nobody)
        await manager.authAndDiag.noteMissingKey(for: desk)
        XCTAssertEqual(manager.pairingGaps, [desk.id: .noKey(answered: false)])
    }

    func testAPairingMadeWhileThePcWasAskedStands() async {
        let asked = expectation(description: "the PC was asked")
        let paired = DispatchSemaphore(value: 0)
        manager.http = HTTPClient(transport: StubHTTPTransport { request in
            asked.fulfill()
            _ = paired.wait(timeout: .now() + 5)
            return StubHTTPTransport.json(200, "{}", for: request)
        })
        let question = Task { await manager.authAndDiag.noteMissingKey(for: desk) }
        await fulfillment(of: [asked], timeout: 5)
        manager.clearPairingGap(desk.id)
        paired.signal()
        await question.value
        XCTAssertEqual(manager.pairingGaps, [:])
    }

    func testARefusalIsOverWhenThePcIsPairedAgain() async {
        manager.store.remember(desk)
        manager.handleTerminalAuth(desk.id, loud: false)
        XCTAssertEqual(manager.pairingGaps, [desk.id: .refused])
        let key = String(repeating: "1f", count: 32)
        await manager.pairingCoordinator.adoptPairedKey(key, conn: manager.pooledConnection(for: desk), server: desk)
        XCTAssertEqual(manager.pairingGaps, [:])
        XCTAssertEqual(manager.store.refusals, [])
    }

    func testAReconnectNobodyAskedForNotesTheMissingKey() async {
        let noted = expectation(description: "noted, and the PC answered")
        let watch = manager.pairingGapsPublisher
            .first { [desk] in $0 == [desk.id: .noKey(answered: true)] }
            .sink { _ in noted.fulfill() }
        manager.connect(to: desk, intent: .autoReconnect)
        await fulfillment(of: [noted], timeout: 5)
        watch.cancel()
        XCTAssertEqual(manager.get(desk.id)?.state, .idle)
    }

    func testASessionWithoutAKeyIsNotOpened() async {
        for (intent, gaps, failures) in [
            (ConnectIntent.autoReconnect, [desk.id: PairingGap.noKey(answered: true)], [ConnectionFailure]()),
            (.userInitiated, [:], [.noSharedKey])
        ] {
            manager.clearPairingGap(desk.id)
            var seen: [ConnectionFailure] = []
            let watch = manager.events.sink { event in
                if case let .failure(failure) = event {
                    seen.append(failure)
                }
            }
            let conn = manager.pooledConnection(for: desk)
            conn.markConnecting()
            await manager.sessionCoordinator.openSession(conn: conn, server: desk, intent: intent)
            watch.cancel()
            XCTAssertEqual(conn.state, .idle)
            XCTAssertEqual(manager.pairingGaps, gaps, "\(intent)")
            XCTAssertEqual(seen, failures, "\(intent)")
        }
    }
}

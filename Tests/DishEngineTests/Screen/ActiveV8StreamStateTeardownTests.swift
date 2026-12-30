// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

/// Regression tests for Round-4 Wave 0 ScreenCoordinator fixes:
/// - MAC-B1: atomic `ActiveV8StreamState` clears route/channel/capturedChannels on all teardown paths.
/// - MAC-B2: unified `SCREEN_NOT_GRANTED` 403 handler routes through `ScreenSessionReducer`.
/// - MAC-B3: unified quit teardown clears `activeV8Streams` completely.
@MainActor
final class ActiveV8StreamStateTeardownTests: XCTestCase {

    private func makeCoordinator() throws -> (coordinator: ScreenCoordinator, store: ConnectionStore, cleanup: () -> Void) {
        let suite = "ActiveV8StreamStateTeardown.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store)
        let coordinator = ScreenCoordinator(wifi: wifi, ticker: ManualTicker())
        return (coordinator, store, {
            coordinator.stop()
            defaults.removePersistentDomain(forName: suite)
        })
    }

    private func seedV8Stream(_ coordinator: ScreenCoordinator, connectionId: String) {
        let entry = MultiStreamEntryDto(
            id: 901,
            displayId: "disp-2",
            isVirtualDisplay: false,
            isSelf: true,
            inputMode: .interactive
        )
        coordinator.seedActiveV8StreamForTesting(
            ActiveV8StreamState(
                streamId: 901,
                displayId: "disp-2",
                details: entry,
                audioRoute: .both,
                audioChannels: 8,
                capturedChannels: 6
            ),
            for: connectionId
        )
        var snap = PcScreenSnapshot(connectionId: connectionId)
        snap.state = ScreenStateResponse(
            epoch: 10,
            multiStream: MultiStreamMetaDto(enabled: true, callerRole: .guest, maxStreams: 4)
        )
        coordinator.snapshots[connectionId] = snap
        coordinator.activePlaySession = .satellite(connectionId: connectionId)
    }

    func testTearDownActiveMediaForConnectionClearsAllV8FieldsAtomically() throws {
        let (coordinator, _, cleanup) = try makeCoordinator()
        defer { cleanup() }
        let pcId = "mid:v8-teardown"
        seedV8Stream(coordinator, connectionId: pcId)

        coordinator.tearDownActiveMediaForConnection(pcId)
        coordinator.updatePlayWindowAndMenuBar()

        XCTAssertNil(coordinator.activeV8Streams[pcId])
        XCTAssertEqual(coordinator.playWindow.audioStream.audioRouteV8, .withStream)
        XCTAssertNil(coordinator.playWindow.audioStream.capturedChannels)
        XCTAssertEqual(coordinator.playWindow.audioStream.channels, ScreenMediaConstants.audioChannels)
    }

    func testStopActivePlaySessionClearsAllV8FieldsAtomically() async throws {
        let (coordinator, _, cleanup) = try makeCoordinator()
        defer { cleanup() }
        let pcId = "mid:v8-handoff"
        seedV8Stream(coordinator, connectionId: pcId)

        await coordinator.stopActivePlaySessionIfNeeded(exceptConnectionId: "mid:other")
        coordinator.updatePlayWindowAndMenuBar()

        XCTAssertNil(coordinator.activeV8Streams[pcId])
        XCTAssertEqual(coordinator.playWindow.audioStream.audioRouteV8, .withStream)
        XCTAssertNil(coordinator.playWindow.audioStream.capturedChannels)
    }

    func testUnifiedQuitTeardownClearsAllV8StateAndRespectsEmptyState() async throws {
        let (coordinator, _, cleanup) = try makeCoordinator()
        defer { cleanup() }
        let pcId = "mid:v8-quit"
        seedV8Stream(coordinator, connectionId: pcId)
        XCTAssertTrue(coordinator.hasActiveScreenToFlushOnQuit)

        await coordinator.flushStopForQuit()
        XCTAssertTrue(coordinator.activeV8Streams.isEmpty)
        XCTAssertFalse(coordinator.hasActiveScreenToFlushOnQuit)

        seedV8Stream(coordinator, connectionId: pcId)
        coordinator.stopAllForQuit()
        XCTAssertTrue(coordinator.activeV8Streams.isEmpty)
    }

    func testUnifiedScreenNotGrantedHandlerRevokesOnlyOnExplicitCodeAndTearsDownV8() async throws {
        let (coordinator, store, cleanup) = try makeCoordinator()
        defer { cleanup() }
        let pcId = "mid:v8-403"
        store.markScreenGranted(for: pcId)
        seedV8Stream(coordinator, connectionId: pcId)

        // Role-scoped FORBIDDEN must NOT revoke or tear down active v8 stream.
        let revokedOnForbidden = await coordinator.handleScreenNotGrantedIfNeeded(
            operation: .fetchState,
            httpStatus: 403,
            code: ProtocolConstants.forbiddenCode,
            error: "Admin required",
            for: pcId
        )
        XCTAssertFalse(revokedOnForbidden)
        XCTAssertEqual(store.screenGrant(for: pcId)?.granted, true)
        XCTAssertNotNil(coordinator.activeV8Streams[pcId])

        // Explicit SCREEN_NOT_GRANTED revokes grant AND atomically tears down v8 stream.
        let revokedOnGrant = await coordinator.handleScreenNotGrantedIfNeeded(
            operation: .createStream,
            httpStatus: 403,
            code: ProtocolConstants.screenNotGrantedCode,
            error: "Screen not granted",
            for: pcId
        )
        XCTAssertTrue(revokedOnGrant)
        XCTAssertEqual(store.screenGrant(for: pcId)?.granted, false)
        XCTAssertNil(coordinator.activeV8Streams[pcId])
    }
}

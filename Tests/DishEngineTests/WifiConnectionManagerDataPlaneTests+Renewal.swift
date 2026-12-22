// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

extension WifiConnectionManagerDataPlaneTests {

    func testLateRekeyDenialCannotUndoSuccessfulResend() async throws {
        let conn = try await connectWithAppliedSlot()
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        let rekey = await holdRekey(on: conn)

        satellite.controllerApplyFailure = nil
        await manager.resendSlot("slot-a", on: conn)
        XCTAssertEqual(conn.slotTable.applyCount(of: "slot-a"), 2)
        XCTAssertFalse(conn.backendUnavailable)

        XCTAssertTrue(satellite.releaseHeldPut())
        await rekey.value
        XCTAssertFalse(conn.backendUnavailable)
        XCTAssertEqual(conn.slotTable.applyCount(of: "slot-a"), 2)
    }

    func testLateRekeySuccessCannotHideResendDenial() async throws {
        let conn = try await connectWithAppliedSlot()
        let rekey = await holdRekey(on: conn)

        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        await manager.resendSlot("slot-a", on: conn)
        XCTAssertTrue(conn.backendUnavailable)

        XCTAssertTrue(satellite.releaseHeldPut())
        await rekey.value
        XCTAssertTrue(conn.backendUnavailable)
        XCTAssertEqual(conn.slotTable.applyCount(of: "slot-a"), 1)
    }

    func testLateRekeyCannotReverseASettledRegistration() async throws {
        let conn = try await connectAndAwaitLive()
        let put = await holdSlotDenial(on: conn)
        let sent = manager.submittedSlots(on: conn)
        XCTAssertTrue(satellite.releaseHeldPut())
        await put.value
        XCTAssertTrue(conn.backendUnavailable)

        var success = ControllerApplyDto()
        success.ctrlIdx = try XCTUnwrap(conn.controllerIndex(of: "slot-a"))
        success.resultCode = .ok
        manager.recordRenewedSlots([success], sent: sent, conn: conn)
        XCTAssertTrue(conn.backendUnavailable)
        XCTAssertFalse(conn.isSlotApplied("slot-a"))
    }

    private func connectWithAppliedSlot() async throws -> WifiConnection {
        let conn = manager.pooledConnection(for: server)
        conn.attachSlot("slot-a", controllerType: 0, capabilities: .none)
        try await connectAndAwaitLive()
        conn.onTopologyChanged = nil
        XCTAssertEqual(conn.slotTable.applyCount(of: "slot-a"), 1)
        return conn
    }

    func holdRekey(on conn: WifiConnection) async -> Task<Void, Never> {
        satellite.holdNextPut = .session
        let rekey = Task { await self.manager.rekeySession(conn) }
        await waitForHeldPut()
        return rekey
    }
}

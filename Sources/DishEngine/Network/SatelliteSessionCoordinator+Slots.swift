// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Per-controller REST convergence (`PUT`/`DELETE /api/connections/{id}/controllers/{idx}`)
/// and apply-outcome tracking on `SatelliteSessionCoordinator`.
extension SatelliteSessionCoordinator {

    func submittedSlots(on conn: WifiConnection) -> [SubmittedSlot] {
        conn.boundSlotIds.compactMap { slotId in
            guard let descriptor = conn.descriptor(for: slotId) else { return nil }
            if let pending = conn.slotRequests[descriptor.ctrlIdx],
               pending.origin == .controller, pending.slotId == slotId, pending.descriptor == descriptor
            {
                return pending
            }
            let slot = SubmittedSlot(origin: .session, slotId: slotId, descriptor: descriptor)
            conn.slotRequests[descriptor.ctrlIdx] = slot
            return slot
        }
    }

    func syncSlots(_ conn: WifiConnection) async {
        guard let manager, conn.hasLiveSession, let session = conn.localSessionId, let connectionId = conn.connectionId else { return }
        conn.setSlotSyncInFlight(true)
        defer {
            if conn.localSessionId == session {
                conn.setSlotSyncInFlight(false)
            }
        }
        refreshControllerTypes(conn, id: conn.id)
        let pending = conn.takePendingIndices()
        for index in pending.sorted() {
            guard conn.localSessionId == session else { return }
            let proof = await manager.authAndDiag.proofFor(conn.id)
            guard conn.localSessionId == session else { return }
            await syncIndex(index, conn: conn, connectionId: connectionId, proof: proof)
        }
        guard conn.localSessionId == session else { return }
        if conn.hasLiveSession, conn.wantsMouseControl != conn.mouseControlGranted {
            await rekeySession(conn)
        }
    }

    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        conn.convergeIndices([index])
        await syncSlots(conn)
    }

    func recordSessionBackend(_ results: [ControllerApplyDto], sent: [SubmittedSlot], conn: WifiConnection) {
        let current = results.filter { result in
            sent.contains { $0.descriptor.ctrlIdx == result.ctrlIdx && $0.matches(conn) }
        }
        recordBackendResults(current, conn: conn)
    }

    func recordRenewedSlots(_ results: [ControllerApplyDto], sent: [SubmittedSlot], conn: WifiConnection) {
        let current = sent.filter { $0.isCurrent(on: conn) }
        recordSessionBackend(results, sent: current, conn: conn)
        for slot in current where slot.matches(conn) {
            guard let applied = results.first(where: { $0.ctrlIdx == slot.descriptor.ctrlIdx }) else { continue }
            conn.slotRequests[slot.descriptor.ctrlIdx] = nil
            if slot.origin == .controller {
                recordRegistration(applied, slotId: slot.slotId, conn: conn)
            }
        }
    }

    func recordSlotOutcomes(_ response: SessionResponse, sent: [SubmittedSlot], conn: WifiConnection) {
        recordSessionBackend(response.controllers, sent: sent, conn: conn)
        for slot in sent where slot.matches(conn) {
            let applied = response.controllers.first { $0.ctrlIdx == slot.descriptor.ctrlIdx }
            recordRegistration(applied, slotId: slot.slotId, conn: conn)
        }
    }

    func recordSlotOutcome(_ applied: ControllerApplyDto?, index: Int, conn: WifiConnection) {
        guard let slotId = conn.slotId(at: index) else { return }
        if let applied {
            recordBackendResults([applied], conn: conn)
        }
        recordRegistration(applied, slotId: slotId, conn: conn)
    }

    private func syncIndex(_ index: Int, conn: WifiConnection, connectionId: String, proof: String) async {
        guard let slotId = conn.slotId(at: index), let descriptor = conn.descriptor(for: slotId) else {
            return await deleteSlot(index, conn: conn, connectionId: connectionId, proof: proof)
        }
        let slot = SubmittedSlot(origin: .controller, slotId: slotId, descriptor: descriptor)
        await putSlot(slot, conn: conn, connectionId: connectionId, proof: proof)
    }

    private func putSlot(_ slot: SubmittedSlot, conn: WifiConnection, connectionId: String, proof: String) async {
        guard let manager else { return }
        let server = conn.server
        let session = conn.localSessionId
        conn.slotRequests[slot.descriptor.ctrlIdx] = slot
        let resp = await manager.http.putController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: manager.deviceId,
            hmacProof: proof,
            descriptor: slot.descriptor
        )
        guard conn.localSessionId == session, slot.isCurrent(on: conn) else { return }
        conn.slotRequests[slot.descriptor.ctrlIdx] = nil
        if resp.unauthorized || resp.verdict == .unauthorized {
            manager.authAndDiag.handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard slot.matches(conn) else { return }
        if resp.controller?.slotIsLive == true {
            conn.setLastAppliedEpoch(resp.epoch)
        }
        recordSlotOutcome(resp.controller, index: slot.descriptor.ctrlIdx, conn: conn)
    }

    private func recordBackendResults(_ results: [ControllerApplyDto], conn: WifiConnection) {
        if results.contains(where: { $0.resultCode == .backendUnavailable }) {
            conn.markBackendApplyUnavailable()
            refreshCapabilitiesForLiveSession(conn)
        } else if results.contains(where: \.slotIsLive) {
            let wasUnavailable = conn.backendApplyUnavailable || conn.probedBackendAvailable == false
            conn.markBackendApplySucceeded()
            if wasUnavailable {
                refreshCapabilitiesForLiveSession(conn)
            }
        }
    }

    private func recordRegistration(_ applied: ControllerApplyDto?, slotId: String, conn: WifiConnection) {
        if let applied {
            applyAnswers.setAnswer(
                SlotApplyAnswer(result: applied.result, appliedType: applied.appliedType, backend: applied.backend),
                for: SlotKey(connectionId: conn.id, slotId: slotId)
            )
        }
        if let applied, applied.slotIsLive {
            conn.markSlotApplied(slotId)
            motionStatus.setStatus(
                MotionBackendStatus(sinkSupportedForType: applied.motionSinkSupportedForType, backendOk: applied.motionBackendOk),
                for: SlotKey(connectionId: conn.id, slotId: slotId)
            )
        } else {
            manager?.events.send(.failure(.controllerNotApplied))
            manager?.slotRegistrationFailed.send(slotId)
        }
    }

    private func deleteSlot(_ index: Int, conn: WifiConnection, connectionId: String, proof: String) async {
        guard let manager else { return }
        let server = conn.server
        _ = await manager.http.deleteController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            ctrlIdx: index,
            deviceId: manager.deviceId,
            hmacProof: proof
        )
    }
}

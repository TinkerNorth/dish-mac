// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// A registration travels in a slot PUT and can be confirmed by a
/// subsequent whole-session PUT. Only the first answer settles that request.
struct SubmittedSlot {
    enum Origin { case session, controller }

    let requestId = UUID()
    let origin: Origin
    let slotId: String
    let descriptor: ControllerDescriptor

    @MainActor
    func isCurrent(on conn: WifiConnection) -> Bool {
        conn.slotRequests[descriptor.ctrlIdx]?.requestId == requestId
    }

    @MainActor
    func matches(_ conn: WifiConnection) -> Bool {
        conn.descriptor(for: slotId) == descriptor
    }
}

/// The live converge of a session's pads over the per-controller routes
/// (contract §Controller): each index whose descriptor changed is PUT whole,
/// or DELETEd once its pad let go, without rotating the token; the session
/// lives on either way.
extension WifiConnectionManager {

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

    /// Converge the indices the connection queued, lowest first, then the
    /// host-feature grant they may have moved.
    func syncSlots(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let session = conn.localSessionId, let connectionId = conn.connectionId else { return }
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
            let proof = await proofFor(conn.id)
            guard conn.localSessionId == session else { return }
            await syncIndex(index, conn: conn, connectionId: connectionId, proof: proof)
        }
        guard conn.localSessionId == session else { return }
        await convergeHostFeatures(conn)
    }

    /// Ask the satellite again for one bound slot: the Edit Binding
    /// page's apply on a binding it already carries, for the host to confirm.
    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        conn.convergeIndices([index])
        await syncSlots(conn)
    }

    /// The index's pad, PUT whole; an index no pad holds is DELETEd.
    private func syncIndex(_ index: Int, conn: WifiConnection, connectionId: String, proof: String) async {
        guard let slotId = conn.slotId(at: index), let descriptor = conn.descriptor(for: slotId) else {
            return await deleteSlot(index, conn: conn, connectionId: connectionId, proof: proof)
        }
        let slot = SubmittedSlot(origin: .controller, slotId: slotId, descriptor: descriptor)
        await putSlot(slot, conn: conn, connectionId: connectionId, proof: proof)
    }

    /// The grant is computed only at the session PUT (contract
    /// §hostFeatures), so a pick that changed the session's desire rides a
    /// whole PUT through the re-key path: the token rotates on the same
    /// socket and the hot path never blips.
    private func convergeHostFeatures(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, conn.wantsMouseControl != conn.mouseControlGranted else { return }
        await rekeySession(conn)
    }

    private func putSlot(_ slot: SubmittedSlot, conn: WifiConnection, connectionId: String, proof: String) async {
        let server = conn.server
        let session = conn.localSessionId
        conn.slotRequests[slot.descriptor.ctrlIdx] = slot
        let resp = await http.putController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: deviceId,
            hmacProof: proof,
            descriptor: slot.descriptor
        )
        guard conn.localSessionId == session, slot.isCurrent(on: conn) else { return }
        conn.slotRequests[slot.descriptor.ctrlIdx] = nil
        if resp.unauthorized || resp.verdict == .unauthorized {
            handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard slot.matches(conn) else { return }
        let landed = resp.controller.map(\.slotIsLive) ?? false
        if landed {
            conn.setLastAppliedEpoch(resp.epoch)
        }
        recordSlotOutcome(resp.controller, index: slot.descriptor.ctrlIdx, conn: conn)
    }

    /// A 200 session reply can mix successes and failures. One explicit
    /// backend denial takes precedence over a sibling slot's success.
    func recordSessionBackend(_ results: [ControllerApplyDto], sent: [SubmittedSlot], conn: WifiConnection) {
        let current = results.filter { result in
            sent.contains { $0.descriptor.ctrlIdx == result.ctrlIdx && $0.matches(conn) }
        }
        recordBackendResults(current, conn: conn)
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

    /// A renewal answers only the pending registrations it actually carried.
    /// Previously confirmed pads keep their counts and bindings intact.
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

    /// Record the applied slots before going live so the first converge
    /// only picks up pads still awaiting a reply.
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

    private func recordRegistration(_ applied: ControllerApplyDto?, slotId: String, conn: WifiConnection) {
        if let applied {
            recordApplyAnswer(applied, connectionId: conn.id, slotId: slotId)
        }
        if let applied, applied.slotIsLive {
            conn.markSlotApplied(slotId)
            recordMotionStatus(applied, connectionId: conn.id, slotId: slotId)
        } else {
            reportSlotNotApplied(slotId)
        }
    }

    /// The satellite's answer for the slot, live or not, for the bundle.
    private func recordApplyAnswer(_ applied: ControllerApplyDto, connectionId: String, slotId: String) {
        applyAnswers.setAnswer(
            SlotApplyAnswer(result: applied.result, appliedType: applied.appliedType, backend: applied.backend),
            for: SlotKey(connectionId: connectionId, slotId: slotId)
        )
    }

    /// The satellite's word on motion for the binding it just applied.
    private func recordMotionStatus(_ applied: ControllerApplyDto, connectionId: String, slotId: String) {
        motionStatus.setStatus(
            MotionBackendStatus(sinkSupportedForType: applied.motionSinkSupportedForType, backendOk: applied.motionBackendOk),
            for: SlotKey(connectionId: connectionId, slotId: slotId)
        )
    }

    /// Best-effort: a failed DELETE self-heals through the enriched-ack
    /// reconcile or the next session PUT.
    private func deleteSlot(_ index: Int, conn: WifiConnection, connectionId: String, proof: String) async {
        let server = conn.server
        // The next reconcile retries any deletion the host missed.
        _ = await http.deleteController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            ctrlIdx: index,
            deviceId: deviceId,
            hmacProof: proof
        )
    }
}

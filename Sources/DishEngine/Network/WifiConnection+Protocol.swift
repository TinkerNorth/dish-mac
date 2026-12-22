// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol-state setters and non-isolated controller stream senders for
/// `WifiConnection` (split out to keep `WifiConnection.swift` focused on
/// session lifecycle and slot management).
extension WifiConnection {

    // MARK: - Reconcile state

    func setLastAppliedEpoch(_ epoch: Int) {
        lastAppliedEpoch = epoch
    }

    func setMouseControlGrant(_ grant: HostFeatureGrant) {
        mouseControlGranted = grant.granted
        mouseControlDenyReason = grant.granted ? nil : grant.reason
    }

    func setMouseControlGranted(_ granted: Bool) {
        mouseControlGranted = granted
        if granted {
            mouseControlDenyReason = nil
        }
    }

    func setPointerRefused(_ refused: Bool) {
        if pointerRefused != refused {
            pointerRefused = refused
        }
    }

    func setMaxControllers(_ count: Int) {
        let clamped = min(max(count, 1), ProtocolConstants.maxControllersPerConnection)
        if maxControllers != clamped {
            maxControllers = clamped
        }
        editSlots { $0.capacity = clamped }
    }

    func setLastCloseReason(_ reason: CloseReason?) {
        lastCloseReason = reason
    }

    func setPcBusy(_ busy: Bool) {
        pcBusy = busy
    }

    func setIdentityChanged(_ changed: Bool) {
        identityChanged = changed
    }

    /// The probe's word reaches the pads' descriptors too: an audio cap rides
    /// only where the host carries the direction.
    func setHostAudio(_ verdict: HostAudioVerdict) {
        hostAudio = verdict
        editSlots { $0.hostAudio = verdict }
    }

    /// The probe's backend availability verdict, overridden to `false` when a
    /// slot apply in this session returned `.backendUnavailable`.
    var capabilitiesBackendAvailable: Bool? {
        backendApplyUnavailable ? false : probedBackendAvailable
    }

    func setCapabilitiesBackendAvailable(_ available: Bool?) {
        if available == false, !slotTable.appliedSlots().isEmpty, !backendApplyUnavailable {
            return
        }
        probedBackendAvailable = available
        refreshBackendUnavailable()
    }

    func markBackendApplyUnavailable() {
        backendApplyUnavailable = true
        refreshBackendUnavailable()
    }

    /// A live controller apply succeeded: clear any prior `.backendUnavailable`
    /// denial and heal a stale `probedBackendAvailable == false` immediately,
    /// without waiting for a background capabilities refresh.
    func markBackendApplySucceeded() {
        let healedApply = backendApplyUnavailable
        let healedProbe = probedBackendAvailable == false
        guard healedApply || healedProbe else { return }
        backendApplyUnavailable = false
        if healedProbe {
            probedBackendAvailable = true
        }
        refreshBackendUnavailable()
    }

    func refreshBackendUnavailable() {
        let next = isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: capabilitiesBackendAvailable,
            ackBackendAvailable: lastHeartbeatAck?.backendAvailable,
            ackActiveControllers: lastHeartbeatAck.map { Int($0.activeCount) }
        )
        if next != backendUnavailable {
            backendUnavailable = next
        }
    }

    var hasBackendState: Bool {
        probedBackendAvailable != nil || backendApplyUnavailable || backendUnavailable
    }

    func resetBackendState() {
        probedBackendAvailable = nil
        backendApplyUnavailable = false
        backendUnavailable = false
    }

    func setReconcileInFlight(_ inFlight: Bool) {
        reconcileInFlight = inFlight
    }

    func setSlotSyncInFlight(_ inFlight: Bool) {
        isRegisteringController = inFlight
    }

    // MARK: - Streams (controller callback threads)

    nonisolated func sendReport(_ report: GamepadReport, controllerIndex: Int) {
        guard let live = clientRef.get() else { return }
        live.sendReport(controllerIndex: controllerIndex, report: report)
    }

    nonisolated func sendMotion(_ sample: MotionSample, timestampDeltaUs: UInt32, controllerIndex: Int) {
        guard let live = clientRef.get() else { return }
        live.sendMotion(controllerIndex: controllerIndex, sample: sample, timestampDeltaUs: timestampDeltaUs)
    }

    nonisolated func sendBattery(level: UInt8, status: BatteryStatus, controllerIndex: Int) {
        guard let live = clientRef.get() else { return }
        live.sendBattery(controllerIndex: controllerIndex, level: level, status: status)
    }

    nonisolated func sendTouchpad(sample: TouchpadSample, eventTimeMs: UInt32, scrollV: Int16 = 0, controllerIndex: Int) {
        guard let live = clientRef.get() else { return }
        live.sendTouchpad(controllerIndex: controllerIndex, sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV)
    }

    /// Session-scoped pointer frame (MSG_POINTER 0x0016, protocol 5).
    nonisolated func sendSessionPointer(sample: TouchpadSample, eventTimeMs: UInt32, scrollV: Int16 = 0) {
        guard let live = clientRef.get() else { return }
        live.sendSessionPointer(sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV)
    }

    /// One pad's mic lane, from the capture thread; nothing while no session
    /// or for an index beyond the cap. The sequence advances only for a
    /// packet that goes out.
    nonisolated func sendMicAudio(opus: Data, controllerIndex: Int) {
        guard let live = clientRef.get(), micSeqs.indices.contains(controllerIndex) else { return }
        let seq = UInt16(truncatingIfNeeded: micSeqs[controllerIndex].incrementAndGet() - 1)
        live.sendMicAudio(AudioFrame(controllerIndex: UInt8(truncatingIfNeeded: controllerIndex), seq: seq, opus: opus))
    }
}

/// Lock-guarded holder for the live client: written on the main actor,
/// read on the controller callback threads.
final class ClientRef: Sendable {
    private let box = LockedBox<SatelliteClient?>(nil, name: "connection.client")

    func get() -> SatelliteClient? {
        box.get()
    }

    func set(_ newValue: SatelliteClient?) {
        box.set(newValue)
    }
}

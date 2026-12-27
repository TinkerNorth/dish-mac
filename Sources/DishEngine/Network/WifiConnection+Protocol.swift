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

    func setKeyboardControlGrant(_ grant: HostFeatureGrant) {
        if keyboardControlGranted != grant.granted {
            keyboardControlGranted = grant.granted
        }
    }

    func setClipboardGrant(_ grant: HostFeatureGrant) {
        if clipboardGranted != grant.granted {
            clipboardGranted = grant.granted
        }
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

    /// Ask for `hostFeatures.screen` ONLY while the host's capabilities say
    /// `host.screen.supported` and this connection offers protocol 6+.
    var wantsScreen: Bool {
        screenAccess.hostScreenSupported && ProtocolConstants.settledSpeaksV6(offeredProtocolVersion)
    }

    func setScreenCapabilities(
        hostScreenPresent: Bool,
        hostScreenSupported: Bool,
        hostScreenAvailable: Bool,
        hostSoundSupported: Bool,
        hostSoundAvailable: Bool,
        hostPipeline: HostPipelineCapabilities? = nil
    ) {
        var next = screenAccess
        next.hostScreenPresent = hostScreenPresent
        next.hostScreenSupported = hostScreenSupported
        next.hostScreenAvailable = hostScreenAvailable
        next.hostSoundSupported = hostSoundSupported
        next.hostSoundAvailable = hostSoundAvailable
        next.hostPipeline = hostPipeline
        if next != screenAccess {
            screenAccess = next
        }
    }

    func setScreenGrant(_ grant: HostFeatureGrant, present: Bool) {
        guard present else { return }
        var next = screenAccess
        next.screenGranted = grant.granted
        next.screenDenyReason = grant.granted ? nil : grant.reason
        let changed = next != screenAccess
        if changed {
            screenAccess = next
        }
        clientRef.get()?.setScreenHeartbeatState(granted: next.screenGranted, epoch: lastScreenEpoch)
        if changed {
            onScreenGrantChanged?()
        }
    }

    func setLastScreenEpoch(_ epoch: UInt32) {
        lastScreenEpoch = epoch
        clientRef.get()?.setScreenHeartbeatState(granted: screenAccess.screenGranted, epoch: epoch)
    }

    // MARK: - Alive poll

    @discardableResult
    func aliveTick() -> TickOutcome {
        guard let live = clientRef.get() else {
            hooks.onDead()
            return .sessionEnded
        }
        tickSnapshotsAndRekey(live)
        let closeReason = live.sessionCloseReason.get()
        if closeReason >= 0 {
            hooks.onClose(UInt8(truncatingIfNeeded: closeReason))
            return .sessionEnded
        }
        guard live.connectionAlive.get() else {
            hooks.onDead()
            return .sessionEnded
        }
        let faltering = live.missedAcks.get() >= ProtocolConstants.heartbeatMissNotResponding
        let want: SessionState = faltering ? .faltering : .live
        if state != want, hasLiveSession {
            state = want
        }
        let snapshot = live.latencySnapshot()
        publishLatencySample(p50OneWayMs: snapshot.p50OneWayMs, samples: snapshot.samples)
        if !reconcileInFlight, let ack = lastHeartbeatAck,
           reconcileNeeded(
               serverEpoch: Int(ack.epoch),
               serverBitmap: Int(ack.bitmap),
               lastAppliedEpoch: lastAppliedEpoch,
               expectedBitmap: expectedBitmap(slotTable.appliedSlots())
           )
        {
            hooks.reconcile()
        }
        return .running
    }

    func publishLatencySample(p50OneWayMs: Double?, samples: Int) {
        let rounded = p50OneWayMs.map { ($0 * 10).rounded() / 10 }
        latencySamples = samples
        if rounded != latencyOneWayMs {
            latencyOneWayMs = rounded
            telemetryChanged.send()
        }
    }

    private func tickSnapshotsAndRekey(_ live: SatelliteClient) {
        let ack = live.heartbeatAckSnapshot()
        lastHeartbeatAck = ack
        refreshBackendUnavailable()
        let nextOther = ack?.otherSlots ?? 0
        if nextOther != otherSlots {
            otherSlots = nextOther
        }
        let needsRekey = counterNeedsRepush(live.sendCounter)
        if needsRekey, !rekeyRequested {
            rekeyRequested = true
            onRekeyNeeded?()
        }
        if !needsRekey {
            rekeyRequested = false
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

    /// Session-scoped pointer frame (MSG_POINTER 0x0016, protocol 5+; v7 24B when settled >= 7).
    nonisolated func sendSessionPointer(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        guard let live = clientRef.get() else { return }
        live.sendSessionPointer(
            sample: sample,
            eventTimeMs: eventTimeMs,
            scrollV: scrollV,
            scrollH: scrollH,
            eventTimeUs: eventTimeUs
        )
    }

    nonisolated func sendKeyboard(_ packet: KeyboardPacket) {
        clientRef.get()?.sendKeyboard(packet)
    }

    nonisolated func sendTextInput(seq: UInt16, text: String) {
        clientRef.get()?.sendTextInput(seq: seq, text: text)
    }

    nonisolated func sendPointerAbs(_ packet: PointerAbsPacket) {
        clientRef.get()?.sendPointerAbs(packet)
    }

    nonisolated func sendPointerRel(_ packet: PointerRelPacket) {
        clientRef.get()?.sendPointerRel(packet)
    }

    nonisolated func sendClipboardEncoded(_ payload: Data) {
        clientRef.get()?.sendClipboardEncoded(payload)
    }

    nonisolated func sendSessionMode(_ packet: SessionModePacket) {
        clientRef.get()?.sendSessionMode(packet)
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

/// Wait-free holder for the live client: written on the main actor,
/// read lock-free on controller, audio capture, and Play input threads.
final class ClientRef: Sendable {
    private let box = WaitFreeBox<SatelliteClient>(nil, name: "connection.client")

    func get() -> SatelliteClient? {
        box.withValue { $0 }
    }

    func set(_ newValue: SatelliteClient?) {
        box.store(newValue)
    }
}

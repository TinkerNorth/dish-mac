// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// Protocol-state accessors, alive-tick health evaluation, return paths, slot
/// editing, and non-isolated controller/Play stream senders on `WifiConnection`.
extension WifiConnection {

    // MARK: - Grouped state projections

    var localSessionId: UUID? {
        session.proto.localSessionId
    }

    var connectionId: String? {
        session.proto.connectionId
    }

    var protocolCompat: ProtocolCompat {
        session.proto.protocolCompat
    }

    var settledProtocolVersion: Int {
        session.proto.settledProtocolVersion
    }

    var offeredProtocolVersion: Int {
        session.proto.offeredProtocolVersion
    }

    var lastHeartbeatAck: HeartbeatAck? {
        session.proto.lastHeartbeatAck
    }

    var lastAppliedEpoch: Int {
        session.proto.lastAppliedEpoch
    }

    var reconcileInFlight: Bool {
        session.proto.reconcileInFlight
    }

    var lastScreenEpoch: UInt32 {
        session.proto.lastScreenEpoch
    }

    var mouseControlGranted: Bool {
        session.grants.mouseControlGranted
    }

    var mouseControlDenyReason: String? {
        session.grants.mouseControlDenyReason
    }

    var keyboardControlGranted: Bool {
        session.grants.keyboardControlGranted
    }

    var clipboardGranted: Bool {
        session.grants.clipboardGranted
    }

    var pointerRefused: Bool {
        session.grants.pointerRefused
    }

    var screenAccess: ScreenAccessFacts {
        session.grants.screenAccess
    }

    var hostAudio: HostAudioVerdict {
        session.grants.hostAudio
    }

    var otherSlots: Int {
        session.health.otherSlots
    }

    var maxControllers: Int {
        session.health.maxControllers
    }

    var lastCloseReason: CloseReason? {
        session.health.lastCloseReason
    }

    var pcBusy: Bool {
        session.health.pcBusy
    }

    var identityChanged: Bool {
        session.health.identityChanged
    }

    var backendUnavailable: Bool {
        session.health.backendUnavailable
    }

    var hasBackendState: Bool {
        session.health.hasBackendState
    }

    var probedBackendAvailable: Bool? {
        session.health.probedBackendAvailable
    }

    var backendApplyUnavailable: Bool {
        session.health.backendApplyUnavailable
    }

    var capabilitiesBackendAvailable: Bool? {
        session.health.capabilitiesBackendAvailable
    }

    var latencyOneWayMs: Double? {
        session.health.latencyOneWayMs
    }

    var latencySamples: Int {
        session.health.latencySamples
    }

    var wantsScreen: Bool {
        session.grants.screenAccess.hostScreenSupported && ProtocolConstants.settledSpeaksV6(offeredProtocolVersion)
    }

    var boundSlotIds: [String] {
        slotTable.boundSlotIds
    }

    var hasRoomForAnotherSlot: Bool {
        slotTable.hasRoom
    }

    var desiredDescriptors: [ControllerDescriptor] {
        slotTable.descriptors
    }

    var wantsMouseControl: Bool {
        slotTable.wantsMouseControl
    }

    var returnPaths: ReturnPathHandlers {
        session.returnPaths
    }

    var hasRumbleHandler: Bool {
        session.returnPaths.rumble != nil
    }

    var hasLightbarHandler: Bool {
        session.returnPaths.lightbar != nil
    }

    var slotRequests: [Int: SubmittedSlot] {
        get { session.sync.slotRequests }
        set { session.sync.slotRequests = newValue }
    }

    var onTopologyChanged: (() -> Void)? {
        get { session.callbacks.onTopologyChanged }
        set { session.callbacks.onTopologyChanged = newValue }
    }

    var onSessionClose: ((CloseReason) -> Void)? {
        get { session.callbacks.onSessionClose }
        set { session.callbacks.onSessionClose = newValue }
    }

    var onClientChanged: (() -> Void)? {
        get { session.callbacks.onClientChanged }
        set { session.callbacks.onClientChanged = newValue }
    }

    // MARK: - Protocol, grants & health mutators

    func setLastAppliedEpoch(_ epoch: Int) {
        session.proto.lastAppliedEpoch = epoch
    }

    func setReconcileInFlight(_ inFlight: Bool) {
        session.proto.reconcileInFlight = inFlight
    }

    func setSlotSyncInFlight(_ inFlight: Bool) {
        isRegisteringController = inFlight
    }

    func applyFeatureGrants(mouse: HostFeatureGrant, keyboard: HostFeatureGrant, clipboard: HostFeatureGrant) {
        session.grants.mouseControlGranted = mouse.granted
        session.grants.mouseControlDenyReason = mouse.granted ? nil : mouse.reason
        session.grants.keyboardControlGranted = keyboard.granted
        session.grants.clipboardGranted = clipboard.granted
        emitStructuralChange()
    }

    func setScreenCapabilities(
        hostScreenPresent: Bool,
        hostScreenSupported: Bool,
        hostScreenAvailable: Bool,
        hostSoundSupported: Bool,
        hostSoundAvailable: Bool,
        hostPipeline: HostPipelineCapabilities? = nil
    ) {
        if session.setScreenCapabilities(
            hostScreenPresent: hostScreenPresent,
            hostScreenSupported: hostScreenSupported,
            hostScreenAvailable: hostScreenAvailable,
            hostSoundSupported: hostSoundSupported,
            hostSoundAvailable: hostSoundAvailable,
            hostPipeline: hostPipeline
        ) {
            emitStructuralChange()
        }
    }

    func setScreenGrant(_ grant: HostFeatureGrant, present: Bool) {
        guard present else { return }
        if session.setScreenGrant(grant, client: clientRef.get()) {
            emitStructuralChange()
            session.callbacks.onScreenGrantChanged?()
        }
    }

    func setLastScreenEpoch(_ epoch: UInt32) {
        session.proto.lastScreenEpoch = epoch
        clientRef.get()?.setScreenHeartbeatState(granted: session.grants.screenAccess.screenGranted, epoch: epoch)
    }

    func setMaxControllers(_ count: Int) {
        let clamped = min(max(count, 1), ProtocolConstants.maxControllersPerConnection)
        if session.health.maxControllers != clamped {
            session.health.maxControllers = clamped
            emitStructuralChange()
        }
        editSlots { $0.capacity = clamped }
    }

    func setLastCloseReason(_ reason: CloseReason?) {
        session.health.lastCloseReason = reason
        emitStructuralChange()
    }

    func setPcBusy(_ busy: Bool) {
        session.health.pcBusy = busy
        emitStructuralChange()
    }

    func setIdentityChanged(_ changed: Bool) {
        session.health.identityChanged = changed
        emitStructuralChange()
    }

    func setHostAudio(_ verdict: HostAudioVerdict) {
        session.grants.hostAudio = verdict
        emitStructuralChange()
        editSlots { $0.hostAudio = verdict }
    }

    func setCapabilitiesBackendAvailable(_ available: Bool?) {
        if available == false, !slotTable.appliedSlots().isEmpty, !session.health.backendApplyUnavailable {
            return
        }
        session.health.probedBackendAvailable = available
        refreshBackendUnavailable()
    }

    func markBackendApplyUnavailable() {
        session.health.backendApplyUnavailable = true
        refreshBackendUnavailable()
    }

    func markBackendApplySucceeded() {
        if session.markBackendApplySucceeded() {
            emitStructuralChange()
        }
    }

    func refreshBackendUnavailable() {
        if session.health.refreshBackendUnavailable(ack: session.proto.lastHeartbeatAck) {
            emitStructuralChange()
        }
    }

    // MARK: - Alive poll

    @discardableResult
    func aliveTick() -> TickOutcome {
        guard let live = clientRef.get() else {
            session.callbacks.hooks.onDead()
            return .sessionEnded
        }
        let poll = session.pollSnapshotsAndRekey(live: live)
        if poll.structuralChanged {
            emitStructuralChange()
        }
        if poll.needsRekey {
            session.callbacks.onRekeyNeeded?()
        }
        let closeReason = live.sessionCloseReason.get()
        if closeReason >= 0 {
            session.callbacks.hooks.onClose(UInt8(truncatingIfNeeded: closeReason))
            return .sessionEnded
        }
        guard live.connectionAlive.get() else {
            session.callbacks.hooks.onDead()
            return .sessionEnded
        }
        let want: SessionState = live.missedAcks.get() >= ProtocolConstants.heartbeatMissNotResponding ? .faltering : .live
        if state != want, hasLiveSession {
            state = want
        }
        let snapshot = live.latencySnapshot()
        publishLatencySample(p50OneWayMs: snapshot.p50OneWayMs, samples: snapshot.samples)
        if session.shouldReconcile(appliedSlots: slotTable.appliedSlots()) {
            session.callbacks.hooks.reconcile()
        }
        return .running
    }

    func publishLatencySample(p50OneWayMs: Double?, samples: Int) {
        if session.recordLatencySample(p50OneWayMs: p50OneWayMs, samples: samples) {
            telemetryChanged.send()
        }
    }

    // MARK: - Return paths & slots

    func setFeedbackRoutes(_ routes: FeedbackRoutes) {
        session.setFeedbackRoutes(routes, client: client)
    }

    func setTriggerEffectsHandler(_ handler: @escaping @Sendable (TriggerEffectsCommand) -> Void) {
        session.returnPaths.triggerEffects = handler
        client?.onTriggerEffects = handler
    }

    func setPlayerLedsHandler(_ handler: @escaping @Sendable (PlayerLedsCommand) -> Void) {
        session.returnPaths.playerLeds = handler
        client?.onPlayerLeds = handler
    }

    func setPadAudio(_ pad: PadAudioHandlers?, controllerIndex: Int) {
        let snapshot = padAudio.set(pad, for: controllerIndex)
        session.returnPaths.apply(audio: snapshot)
        if let client {
            session.returnPaths.install(on: client)
        }
    }

    func controllerIndex(of slotId: String) -> Int? {
        slotTable.controllerIndex(of: slotId)
    }

    func slotId(at index: Int) -> String? {
        slotTable.slotId(at: index)
    }

    func descriptor(for slotId: String) -> ControllerDescriptor? {
        slotTable.descriptor(for: slotId)
    }

    func desiredSlots() -> [DesiredSlot] {
        slotTable.desiredSlots()
    }

    func isSlotApplied(_ slotId: String) -> Bool {
        slotTable.isApplied(slotId)
    }

    func applyCountPublisher(of slotId: String) -> AnyPublisher<Int, Never> {
        slotTablePublisher.map { $0.applyCount(of: slotId) }.removeDuplicates().eraseToAnyPublisher()
    }

    @discardableResult
    func attachSlot(_ slotId: String, controllerType: Int, capabilities: ControllerCapabilities, family: PadFamily = .other) -> Int? {
        let before = slotTable.descriptor(for: slotId)
        let index = editSlots { $0.attach(slotId, controllerType: controllerType, capabilities: capabilities, family: family) }
        guard let index else { return nil }
        if before != nil, before == slotTable.descriptor(for: slotId) {
            convergeIndices([index])
        }
        return index
    }

    func detachSlot(_ slotId: String) {
        editSlots { $0.detach(slotId) }
    }

    func renameSlot(from oldId: String, to newId: String, capabilities: ControllerCapabilities, family: PadFamily) {
        editSlots { $0.renameSlot(from: oldId, to: newId, capabilities: capabilities, family: family) }
    }

    func markSlotApplied(_ slotId: String) {
        editSlots { $0.markApplied(slotId) }
    }

    func setCapabilities(_ capabilities: ControllerCapabilities, for slotId: String) {
        editSlots { $0.setCapabilities(capabilities, for: slotId) }
    }

    func setControllerType(_ type: Int, for slotId: String) {
        editSlots { $0.setControllerType(type, for: slotId) }
    }

    func setTypeOffersDs4(_ offers: Bool, for slotId: String) {
        editSlots { $0.setTypeOffersDs4(offers, for: slotId) }
    }

    func setHostMouseControl(_ available: Bool) {
        editSlots { $0.hostMouseControl = available }
    }

    func setAudioRefusals(playback: Bool, capture: Bool, for slotId: String) {
        editSlots { $0.setAudioRefusals(playback: playback, capture: capture, for: slotId) }
    }

    func setForwardingFlags(_ flags: ForwardingFlags) {
        editSlots { $0.connectionFlags = flags }
    }

    func setSlotFlags(_ flags: [String: ForwardingFlags]) {
        editSlots { $0.slotFlags = flags }
    }

    // MARK: - Non-isolated streams (controller & Play input threads)

    nonisolated func sendReport(_ report: GamepadReport, controllerIndex: Int) {
        clientRef.get()?.sendReport(controllerIndex: controllerIndex, report: report)
    }

    nonisolated func sendMotion(_ sample: MotionSample, timestampDeltaUs: UInt32, controllerIndex: Int) {
        clientRef.get()?.sendMotion(controllerIndex: controllerIndex, sample: sample, timestampDeltaUs: timestampDeltaUs)
    }

    nonisolated func sendBattery(level: UInt8, status: BatteryStatus, controllerIndex: Int) {
        clientRef.get()?.sendBattery(controllerIndex: controllerIndex, level: level, status: status)
    }

    nonisolated func sendTouchpad(sample: TouchpadSample, eventTimeMs: UInt32, scrollV: Int16 = 0, controllerIndex: Int) {
        clientRef.get()?.sendTouchpad(controllerIndex: controllerIndex, sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV)
    }

    nonisolated func sendSessionPointer(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        clientRef.get()?.sendSessionPointer(
            sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, scrollH: scrollH, eventTimeUs: eventTimeUs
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

    nonisolated func sendMicAudio(opus: Data, controllerIndex: Int) {
        guard let live = clientRef.get(), micSeqs.indices.contains(controllerIndex) else { return }
        let seq = UInt16(truncatingIfNeeded: micSeqs[controllerIndex].incrementAndGet() - 1)
        live.sendMicAudio(AudioFrame(controllerIndex: UInt8(truncatingIfNeeded: controllerIndex), seq: seq, opus: opus))
    }
}

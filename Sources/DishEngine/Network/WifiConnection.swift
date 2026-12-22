// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation
import Observation

/// How far one satellite's live link has progressed. The UI-facing
/// `LinkState` folds pairing and discovery in on top of this.
///
/// - `idle`: no session. `linking`: the handshake is in flight. `live`:
///   acks flowing. `faltering`: live, but the missed-ack count reached the
///   "not responding" threshold. `stale`: acks stopped while a key is still
///   held, and a silent retry is pending.
enum SessionState {
    case idle
    case linking
    case live
    case faltering
    case stale
}

/// The manager's policy callbacks, installed at `markConnected`. The
/// connection observes the wire and calls out; every decision lives in the
/// manager. All three fire on the main actor from the alive tick.
struct SessionHooks {
    /// Five consecutive missed acks.
    var onDead: () -> Void = {}
    /// An authenticated close-notify reason byte, raw so an unknown future
    /// reason still routes.
    var onClose: (UInt8) -> Void = { _ in }
    /// The enriched ack's epoch or bitmap drifted from the applied belief.
    var reconcile: () -> Void = {}
}

/// One live or potential session to a satellite. Owns the UDP client while
/// live; topology rides REST through the manager, never UDP.
@MainActor
@Observable
package final class WifiConnection: Identifiable {

    package let id: String
    private(set) var server: DiscoveredServer {
        didSet { emitStructuralChange() }
    }

    private(set) var state: SessionState = .idle {
        didSet { emitStructuralChange() }
    }

    /// The pads this session carries, each on its own controller index.
    private(set) var slotTable = SatelliteSlotTable() {
        didSet {
            slotTableSubject.send(slotTable)
            emitStructuralChange()
        }
    }

    /// True while the manager's per-slot PUT or DELETE is in flight.
    var isRegisteringController = false {
        didSet {
            isRegisteringSubject.send(isRegisteringController)
            emitStructuralChange()
        }
    }

    /// Median heartbeat round trip halved, to 0.1 ms, nil until the first
    /// paired ack of the session. Updates travel through `telemetryChanged`
    /// rather than structural `changed`.
    private(set) var latencyOneWayMs: Double?

    private(set) var latencySamples = 0

    @ObservationIgnored let changed = PassthroughSubject<Void, Never>()
    @ObservationIgnored let telemetryChanged = PassthroughSubject<Void, Never>()
    @ObservationIgnored private var suppressStructuralChanges = false
    @ObservationIgnored private let slotTableSubject = CurrentValueSubject<SatelliteSlotTable, Never>(SatelliteSlotTable())
    @ObservationIgnored private let isRegisteringSubject = CurrentValueSubject<Bool, Never>(false)

    var slotTablePublisher: AnyPublisher<SatelliteSlotTable, Never> {
        slotTableSubject.eraseToAnyPublisher()
    }

    var isRegisteringPublisher: AnyPublisher<Bool, Never> {
        isRegisteringSubject.eraseToAnyPublisher()
    }

    /// One local lifetime from linking to teardown. The host can reuse its connection id.
    private(set) var localSessionId: UUID?
    private(set) var connectionId: String?
    /// Written on the main actor, read on the controller callback threads.
    let clientRef = ClientRef()
    var client: SatelliteClient? {
        clientRef.get()
    }

    /// The slot id the satellite refused to plug, so the hub rolls back.
    let slotRegistrationFailed = PassthroughSubject<String, Never>()
    /// A bound slot changed while live; the manager converges over REST.
    var onTopologyChanged: (() -> Void)?
    /// The send counter crossed the re-key threshold; fires once per approach.
    var onRekeyNeeded: (() -> Void)?
    /// Observational relay of a parsed close reason; policy rides the hooks.
    var onSessionClose: ((CloseReason) -> Void)?
    /// The live client came or went: the pads' routes hold it.
    var onClientChanged: (() -> Void)?

    private(set) var lastHeartbeatAck: HeartbeatAck?
    /// The epoch of the topology we last applied; -1 while no session.
    var lastAppliedEpoch = -1
    /// Set when the manager's reconcile GET launches, cleared when it lands.
    var reconcileInFlight = false
    /// The controller indices whose descriptor changed while live and wait
    /// for the manager's per-slot PUT or DELETE.
    private var pendingIndices: Set<Int> = []
    @ObservationIgnored var pendingSlotPuts: [String: SubmittedSlot] = [:]

    /// What the last negotiation said about the satellite's version.
    private(set) var protocolCompat: ProtocolCompat = .unknown {
        didSet { emitStructuralChange() }
    }

    /// The session grant's word on host mouse control, for the diagnostics and PC card.
    var mouseControlGranted = false {
        didSet { emitStructuralChange() }
    }

    /// Protocol-constant deny reason (`disabledByHost` vs `notSupported`), nil when granted or unset.
    var mouseControlDenyReason: String? {
        didSet { emitStructuralChange() }
    }

    /// Windows UIPI `MSG_POINTER_REFUSED` (0x0017) state for the live session.
    var pointerRefused = false {
        didSet { emitStructuralChange() }
    }

    /// Aggregate slots held by other clients from `HeartbeatAck.otherSlots` (D-66).
    private(set) var otherSlots = 0 {
        didSet { emitStructuralChange() }
    }

    /// Dynamic slot ceiling reported by the receiver (up to 16 on Satellite).
    var maxControllers = ProtocolConstants.maxControllersPerConnection {
        didSet { emitStructuralChange() }
    }

    /// Last authenticated close-notify reason, cleared on fresh connect.
    var lastCloseReason: CloseReason? {
        didSet { emitStructuralChange() }
    }

    /// Last connect refused because the receiver answered HTTP 503.
    var pcBusy = false {
        didSet { emitStructuralChange() }
    }

    /// Last connect aborted due to TOFU certificate mismatch (`P14`).
    var identityChanged = false {
        didSet { emitStructuralChange() }
    }

    /// What the satellite will carry of the pad's audio, from its probe at
    /// session open; nothing until then.
    var hostAudio = HostAudioVerdict.none {
        didSet { emitStructuralChange() }
    }

    /// Backend availability reported by the capabilities probe (`nil` for
    /// unread or legacy satellites); cleared on session teardown.
    var probedBackendAvailable: Bool?
    /// True once a slot apply in this session returned `.backendUnavailable`.
    var backendApplyUnavailable = false
    /// Derived backend-unavailability flag for structural UI summaries.
    var backendUnavailable = false {
        didSet { emitStructuralChange() }
    }

    /// Each controller index's mic lane sequence, monotonic for this
    /// connection's lifetime: across a mute, a re-key and a reconnect, so the
    /// satellite's reorder window never reads a restart as a burst of late
    /// frames.
    let micSeqs = (0 ..< ProtocolConstants.maxControllersPerConnection).map { _ in AtomicInt(0) }
    /// Each pad's audio handlers by controller index, for the receive queue.
    let padAudio = PadAudioTable()
    /// The version the live session speaks; the floor while no session.
    private(set) var settledProtocolVersion = ProtocolConstants.protocolVersionMin
    /// The version the next pairing or session PUT offers. A 409 whose range
    /// still overlaps ours lowers it, and the lowered offer sticks to this
    /// connection so a retry never repeats the rejected number.
    private(set) var offeredProtocolVersion = ProtocolConstants.protocolVersion

    private var hooks = SessionHooks()
    private let tickIntervalNs: UInt64
    private var aliveTask: Task<Void, Never>?
    private var rekeyRequested = false
    /// Cached so a reconnect's fresh client gets every handler again.
    var returnPaths: ReturnPathHandlers

    init(id: String, server: DiscoveredServer, tickIntervalNs: UInt64 = 1_000_000_000) {
        self.id = id
        self.server = server
        self.tickIntervalNs = tickIntervalNs
        returnPaths = ReturnPathHandlers(audio: padAudio)
    }

    package static func idFor(_ server: DiscoveredServer) -> String {
        server.id
    }

    /// Linking, live or faltering: a connect must not restart this.
    var hasSession: Bool {
        state == .live || state == .linking || state == .faltering
    }

    /// Live or faltering: REST may be healthy while UDP acks are lossy, so
    /// converges, re-keys and reconciles still run.
    var hasLiveSession: Bool {
        state == .live || state == .faltering
    }

    func updateServer(_ server: DiscoveredServer) {
        guard self.server != server else { return }
        self.server = server
    }

    func markConnecting() {
        if hasLiveSession {
            return
        }
        withCoalescedChange {
            localSessionId = localSessionId ?? UUID()
            lastCloseReason = nil
            pcBusy = false
            identityChanged = false
            resetBackendState()
            state = .linking
        }
    }

    private func emitStructuralChange() {
        if !suppressStructuralChanges {
            changed.send()
        }
    }

    private func withCoalescedChange(_ body: () -> Void) {
        let wasSuppressed = suppressStructuralChanges
        suppressStructuralChanges = true
        body()
        suppressStructuralChanges = wasSuppressed
        if !wasSuppressed {
            changed.send()
        }
    }

    // MARK: - The pads

    /// Every edit of the pads lands here, published once: each index whose
    /// descriptor the edit changed converges while live.
    @discardableResult
    func editSlots<Result>(_ edit: (inout SatelliteSlotTable) -> Result) -> Result {
        let before = slotTable.descriptorsByIndex()
        var table = slotTable
        let result = edit(&table)
        if table != slotTable {
            slotTable = table
        }
        convergeIndices(changedIndices(before, table.descriptorsByIndex()))
        return result
    }

    /// Queue the indices for the manager's per-slot routes; nothing while no
    /// session, whose next PUT carries the whole set.
    func convergeIndices(_ indices: Set<Int>) {
        guard hasLiveSession, !indices.isEmpty else { return }
        pendingIndices.formUnion(indices)
        onTopologyChanged?()
    }

    /// The indices waiting for the manager, handed over once.
    func takePendingIndices() -> Set<Int> {
        let taken = pendingIndices
        pendingIndices = []
        return taken
    }

    // MARK: - Protocol version

    /// A 409 left a lower version to offer.
    func setOfferedProtocolVersion(_ version: Int) {
        offeredProtocolVersion = version
    }

    /// The PUT settled: the frames key off this, and the chip follows.
    func adoptProtocol(_ outcome: ProtocolOutcome) {
        settledProtocolVersion = outcome.settledVersion
        protocolCompat = compatForOutcome(outcome)
    }

    /// A terminal 409: the row keeps saying which end must update.
    func setProtocolCompat(_ compat: ProtocolCompat) {
        protocolCompat = compat
    }

    // MARK: - Session lifecycle

    /// Go live: start the receive loop, the heartbeat and the alive tick.
    /// `epoch` is the PUT response's epoch, the reconcile baseline.
    func markConnected(client: SatelliteClient, connectionId: String, epoch: Int, hooks: SessionHooks) {
        guard state == .linking else { return }
        let hadLatency = latencyOneWayMs != nil
        clientRef.set(client)
        onClientChanged?()
        withCoalescedChange {
            self.connectionId = connectionId
            self.hooks = hooks
            state = .live
            lastHeartbeatAck = nil
            lastAppliedEpoch = epoch
            reconcileInFlight = false
            rekeyRequested = false
            latencyOneWayMs = nil
            latencySamples = 0
            refreshBackendUnavailable()
        }
        if hadLatency {
            telemetryChanged.send()
        }
        installClientHandlers(client)
        client.startReceiveLoop()
        client.startHeartbeat()
        startAliveTick()
        // A slot attached while linking missed the PUT's descriptor snapshot.
        convergeIndices(slotTable.unappliedIndices)
    }

    private func installClientHandlers(_ client: SatelliteClient) {
        returnPaths.install(on: client)
        client.onPointerRefused = { [weak self] command in
            Task { @MainActor [weak self] in
                self?.setPointerRefused(command.refused)
            }
        }
        client.onSessionClose = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.onSessionClose?(reason)
            }
        }
    }

    private func startAliveTick() {
        let interval = tickIntervalNs
        aliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { return }
                if aliveTick() == .sessionEnded {
                    return
                }
            }
        }
    }

    enum TickOutcome {
        case running
        case sessionEnded
    }

    func markDisconnected() {
        teardown(parkedOn: .idle)
    }

    /// Death-path teardown: the row reads "Unsteady" through the backoff
    /// window instead of flicking straight to offline.
    func parkStaleAwaitingRetry() {
        teardown(parkedOn: .stale)
    }

    private func teardown(parkedOn endState: SessionState) {
        let existing = clientRef.get()
        let nothingToTearDown = state == .idle && existing == nil && endState == .idle && !hasBackendState
        if nothingToTearDown {
            return
        }
        let hadLatency = latencyOneWayMs != nil
        aliveTask?.cancel()
        aliveTask = nil
        existing?.closeSocket()
        clientRef.set(nil)
        onClientChanged?()
        withCoalescedChange {
            isRegisteringController = false
            localSessionId = nil
            connectionId = nil
            lastHeartbeatAck = nil
            lastAppliedEpoch = -1
            reconcileInFlight = false
            pendingIndices = []
            pendingSlotPuts = [:]
            slotTable.clearApplied()
            slotTable.hostAudio = .none
            mouseControlGranted = false
            mouseControlDenyReason = nil
            pointerRefused = false
            otherSlots = 0
            hostAudio = .none
            resetBackendState()
            hooks = SessionHooks()
            latencyOneWayMs = nil
            latencySamples = 0
            state = endState
        }
        if hadLatency {
            telemetryChanged.send()
        }
    }
}

extension WifiConnection {
    /// One alive poll: a latched close first, then death, then the live and
    /// faltering flip, then the readouts and the drift check.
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
        flipLiveOrFaltering(live)
        publishLatency(live)
        evaluateReconcile()
        return .running
    }

    private func flipLiveOrFaltering(_ live: SatelliteClient) {
        let faltering = live.missedAcks.get() >= ProtocolConstants.heartbeatMissNotResponding
        let want: SessionState = faltering ? .faltering : .live
        if state != want, hasLiveSession {
            state = want
        }
    }

    /// Mutate only when the displayed figure moved, and publish exclusively on
    /// `telemetryChanged` so 1 Hz RTT jitter never fires structural `changed`.
    private func publishLatency(_ live: SatelliteClient) {
        let snapshot = live.latencySnapshot()
        publishLatencySample(p50OneWayMs: snapshot.p50OneWayMs, samples: snapshot.samples)
    }

    func publishLatencySample(p50OneWayMs: Double?, samples: Int) {
        let rounded = p50OneWayMs.map { ($0 * 10).rounded() / 10 }
        latencySamples = samples
        if rounded != latencyOneWayMs {
            latencyOneWayMs = rounded
            telemetryChanged.send()
        }
    }

    private func evaluateReconcile() {
        guard !reconcileInFlight, let ack = lastHeartbeatAck else { return }
        let drifted = reconcileNeeded(
            serverEpoch: Int(ack.epoch),
            serverBitmap: Int(ack.bitmap),
            lastAppliedEpoch: lastAppliedEpoch,
            expectedBitmap: expectedBitmap(slotTable.appliedSlots())
        )
        if drifted {
            hooks.reconcile()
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
}

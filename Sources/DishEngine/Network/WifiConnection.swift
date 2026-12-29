// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// One live or potential session to a satellite. Owns the UDP client while
/// live; topology rides REST through the manager, never UDP.
@MainActor
package final class WifiConnection: Identifiable {

    enum TickOutcome {
        case running
        case sessionEnded
    }

    package let id: String

    private(set) var server: DiscoveredServer {
        didSet { emitStructuralChange() }
    }

    var state: SessionState = .idle {
        didSet { emitStructuralChange() }
    }

    private(set) var slotTable = SatelliteSlotTable() {
        didSet {
            slotTableSubject.send(slotTable)
            emitStructuralChange()
        }
    }

    var isRegisteringController = false {
        didSet {
            isRegisteringSubject.send(isRegisteringController)
            emitStructuralChange()
        }
    }

    let changed = PassthroughSubject<Void, Never>()
    let telemetryChanged = PassthroughSubject<Void, Never>()
    let clientChanged = PassthroughSubject<Void, Never>()
    let slotRegistrationFailed = PassthroughSubject<String, Never>()
    private let slotTableSubject = CurrentValueSubject<SatelliteSlotTable, Never>(SatelliteSlotTable())
    private let isRegisteringSubject = CurrentValueSubject<Bool, Never>(false)

    /// Written on the main actor, read lock-free on controller & audio threads.
    let clientRef = ClientRef()
    let micSeqs = (0 ..< ProtocolConstants.maxControllersPerConnection).map { _ in AtomicInt(0) }
    let padAudio = PadAudioTable()
    private let tickIntervalNs: UInt64
    var session: WifiSessionState

    init(id: String, server: DiscoveredServer, tickIntervalNs: UInt64 = 1_000_000_000) {
        self.id = id
        self.server = server
        self.tickIntervalNs = tickIntervalNs
        session = WifiSessionState(audio: padAudio)
    }

    package static func idFor(_ server: DiscoveredServer) -> String {
        server.id
    }

    var client: SatelliteClient? {
        clientRef.get()
    }

    var slotTablePublisher: AnyPublisher<SatelliteSlotTable, Never> {
        slotTableSubject.eraseToAnyPublisher()
    }

    var isRegisteringPublisher: AnyPublisher<Bool, Never> {
        isRegisteringSubject.eraseToAnyPublisher()
    }

    var hasSession: Bool {
        state == .live || state == .linking || state == .faltering
    }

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
            session.proto.localSessionId = session.proto.localSessionId ?? UUID()
            session.health.lastCloseReason = nil
            session.health.pcBusy = false
            session.health.identityChanged = false
            session.health.resetBackendState()
            state = .linking
        }
    }

    func emitStructuralChange() {
        if !session.suppressStructuralChanges {
            changed.send()
        }
    }

    private func withCoalescedChange(_ body: () -> Void) {
        let wasSuppressed = session.suppressStructuralChanges
        session.suppressStructuralChanges = true
        body()
        session.suppressStructuralChanges = wasSuppressed
        if !wasSuppressed {
            changed.send()
        }
    }

    // MARK: - Pads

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

    func convergeIndices(_ indices: Set<Int>) {
        guard hasLiveSession, !indices.isEmpty else { return }
        session.sync.pendingIndices.formUnion(indices)
        session.callbacks.onTopologyChanged?()
    }

    func takePendingIndices() -> Set<Int> {
        let taken = session.sync.pendingIndices
        session.sync.pendingIndices = []
        return taken
    }

    // MARK: - Session lifecycle

    func markConnected(client: SatelliteClient, connectionId: String, epoch: Int, hooks: SessionHooks) {
        guard state == .linking else { return }
        let hadLatency = session.health.latencyOneWayMs != nil
        clientRef.set(client)
        session.callbacks.onClientChanged?()
        clientChanged.send()
        withCoalescedChange {
            session.proto.connectionId = connectionId
            session.callbacks.hooks = hooks
            state = .live
            session.proto.lastHeartbeatAck = nil
            session.proto.lastAppliedEpoch = epoch
            session.proto.reconcileInFlight = false
            session.proto.rekeyRequested = false
            session.health.latencyOneWayMs = nil
            session.health.latencySamples = 0
            refreshBackendUnavailable()
        }
        if hadLatency {
            telemetryChanged.send()
        }
        installClientHandlers(client)
        client.setScreenHeartbeatState(granted: session.grants.screenAccess.screenGranted, epoch: session.proto.lastScreenEpoch)
        client.startReceiveLoop()
        client.startHeartbeat()
        startAliveTick()
        convergeIndices(slotTable.unappliedIndices)
    }

    private func installClientHandlers(_ client: SatelliteClient) {
        session.returnPaths.install(on: client)
        client.onPointerRefused = { [weak self] command in
            Task { @MainActor [weak self] in
                guard let self, session.grants.pointerRefused != command.refused else { return }
                session.grants.pointerRefused = command.refused
                emitStructuralChange()
            }
        }
        client.onScreenState = { [weak self] notice in
            Task { @MainActor [weak self] in self?.session.callbacks.onScreenStateNotice?(notice.screenEpoch) }
        }
        client.onSessionMode = { [weak self] packet in
            Task { @MainActor [weak self] in self?.session.callbacks.onSessionModeNotice?(packet) }
        }
        client.onClipboard = { [weak self] packet in
            Task { @MainActor [weak self] in self?.session.callbacks.onClipboardChunk?(packet) }
        }
        client.onSessionClose = { [weak self] reason in
            Task { @MainActor [weak self] in self?.session.callbacks.onSessionClose?(reason) }
        }
    }

    private func startAliveTick() {
        let interval = tickIntervalNs
        session.aliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { return }
                if aliveTick() == .sessionEnded {
                    return
                }
            }
        }
    }

    func markDisconnected() {
        teardown(parkedOn: .idle)
    }

    func parkStaleAwaitingRetry() {
        teardown(parkedOn: .stale)
    }

    private func teardown(parkedOn endState: SessionState) {
        let existing = clientRef.get()
        if state == .idle, existing == nil, endState == .idle, !session.health.hasBackendState {
            return
        }

        let hadLatency = session.health.latencyOneWayMs != nil
        session.aliveTask?.cancel()
        session.aliveTask = nil
        existing?.closeSocket()
        clientRef.set(nil)
        session.callbacks.onClientChanged?()
        clientChanged.send()
        withCoalescedChange {
            isRegisteringController = false
            slotTable.clearApplied()
            slotTable.hostAudio = .none
            session.resetForTeardown()
            state = endState
        }
        if hadLatency {
            telemetryChanged.send()
        }
    }

    func setOfferedProtocolVersion(_ version: Int) {
        session.proto.offeredProtocolVersion = version
    }

    func adoptProtocol(_ outcome: ProtocolOutcome) {
        session.proto.settledProtocolVersion = outcome.settledVersion
        session.proto.protocolCompat = compatForOutcome(outcome)
        emitStructuralChange()
    }

    func setProtocolCompat(_ compat: ProtocolCompat) {
        session.proto.protocolCompat = compat
        emitStructuralChange()
    }
}

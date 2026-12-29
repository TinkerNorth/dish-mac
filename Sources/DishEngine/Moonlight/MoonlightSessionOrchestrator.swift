// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Grouped mutable screen, desired-pad, disconnect-memory, and attempt state
/// owned by `MoonlightSessionOrchestrator`.
struct MoonlightSessionOrchestratorState {
    var desired: [String: [MoonlightPadRequest]] = [:]
    var userDisconnectedHostIds: Set<String> = []
    var activeScreenHostId: String?
    var pendingScreenConfig: MoonlightStreamConfig?
    var pendingScreenMailbox: ScreenFrameMailbox?
    var pendingRenegotiateHostId: String?
    var attempts: [String: MoonlightSessionAttempt] = [:]
    var chain: Task<Void, Never>?
}

/// Owns serialized Moonlight session convergence, pad placement, explicit
/// disconnect memory (`D-101`/`D-102`), screen-stream `/resume` renegotiation
/// (`D-103`), and unilateral forget cleanup extracted from `MoonlightConnectionManager`.
@MainActor
final class MoonlightSessionOrchestrator {

    static let rikeyLength = 16

    let store: MoonlightHostStore
    let gateway: MoonlightHostGateway
    let edges: MoonlightSessionEdges
    let random: (Int) -> Data
    let nonce: () -> String
    weak var manager: MoonlightConnectionManager?
    var state = MoonlightSessionOrchestratorState()

    init(
        store: MoonlightHostStore,
        gateway: MoonlightHostGateway,
        edges: MoonlightSessionEdges,
        random: @escaping (Int) -> Data,
        nonce: @escaping () -> String
    ) {
        self.store = store
        self.gateway = gateway
        self.edges = edges
        self.random = random
        self.nonce = nonce
    }

    func serialized(_ work: @escaping @MainActor () async -> Void) {
        let previous = state.chain
        state.chain = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    func awaitQuiet() async {
        await state.chain?.value
    }

    // MARK: - Desired-state convergence & disconnect memory

    func applyDesired(_ desired: [String: [MoonlightPadRequest]]) {
        state.desired = desired
        converge()
    }

    func retrySessions(hostId: String? = nil) {
        if let hostId {
            state.userDisconnectedHostIds.remove(hostId)
        }
        converge()
    }

    func clearUserDisconnected(_ hostId: String) {
        state.userDisconnectedHostIds.remove(hostId)
    }

    func refreshHostOnWake(_ hostId: String) async {
        state.userDisconnectedHostIds.remove(hostId)
        guard let host = manager?.hostFor(hostId) else { return }
        serialized { [weak self] in
            guard let self, let manager = self.manager else { return }
            _ = await manager.prober.probe(host)
            manager.publishSessionHosts()
        }
        await awaitQuiet()
    }

    func reconnectHost(_ hostId: String) {
        state.userDisconnectedHostIds.remove(hostId)
        let hasPads = !(state.desired[hostId]?.isEmpty ?? true)
        if !hasPads, state.activeScreenHostId != hostId, let host = manager?.hostFor(hostId) {
            serialized { [weak self] in
                guard let self, let manager = self.manager else { return }
                _ = await manager.prober.probe(host)
                manager.publishSessionHosts()
            }
            return
        }
        converge()
    }

    func converge() {
        let desired = state.desired
        serialized { [weak self] in await self?.convergeAll(desired) }
    }

    func disconnect(hostId: String) {
        state.userDisconnectedHostIds.insert(hostId)
        if state.activeScreenHostId == hostId {
            clearPendingScreen()
        }
        stopSessionOnly(hostId: hostId)
    }

    func stopAndDropConnection(hostId: String) {
        state.userDisconnectedHostIds.remove(hostId)
        guard let oldConn = manager?.connections.removeValue(forKey: hostId) else { return }
        serialized { [weak self] in
            guard let self else { return }
            await run(oldConn.apply(.stopRequested), on: oldConn)
            manager?.publishSessionHosts()
        }
    }

    func stopSessionsForSleep() {
        guard let manager else { return }
        for hostId in manager.connections.keys.sorted() {
            stopSessionOnly(hostId: hostId)
        }
    }

    func quitHostApp(_ host: MoonlightHost) {
        serialized { [weak self] in await self?.quitNow(host) }
    }

    func forget(hostId: String) {
        serialized { [weak self] in await self?.forgetNow(hostId) }
    }

    // MARK: - Screen-stream launch, live /resume & cancel (D-103 / D-96)

    func startScreenStream(
        hostId: String,
        appId: String,
        appName: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) {
        guard let manager else { return }
        state.userDisconnectedHostIds.remove(hostId)
        manager.memory.rememberApp(hostId: hostId, appId: appId, appName: appName)
        state.activeScreenHostId = hostId
        state.pendingScreenConfig = config
        state.pendingScreenMailbox = frameMailbox
        if let existing = manager.connections[hostId] {
            let currentAppId = state.attempts[hostId]?.appId ?? existing.sessionAppId ?? ""
            let appChanged = !appId.isEmpty && !currentAppId.isEmpty && appId != currentAppId
            if (existing.isStreaming && existing.mediaSession == nil) || (existing.hasSession && appChanged) {
                state.pendingRenegotiateHostId = hostId
            }
        }
        converge()
    }

    func reconfigureScreenStream(
        hostId: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) async -> Bool {
        state.activeScreenHostId = hostId
        state.pendingScreenConfig = config
        state.pendingScreenMailbox = frameMailbox
        state.pendingRenegotiateHostId = hostId
        converge()
        await awaitQuiet()
        guard let conn = manager?.connections[hostId] else { return false }
        return conn.isStreaming && conn.mediaSession != nil
    }

    func stopScreenStream(hostId: String) {
        if state.activeScreenHostId == hostId {
            clearPendingScreen()
        }
        if state.pendingRenegotiateHostId == hostId {
            state.pendingRenegotiateHostId = nil
        }
        state.attempts[hostId]?.preserveAppOnTeardown = true
        manager?.connections[hostId]?.attachMediaSession(nil)
        converge()
    }

    func cancelActiveApp(hostId: String) async {
        if state.activeScreenHostId == hostId {
            clearPendingScreen()
        }
        if state.pendingRenegotiateHostId == hostId {
            state.pendingRenegotiateHostId = nil
        }
        guard let host = manager?.hostFor(hostId) else { return }
        serialized { [weak self] in await self?.quitNow(host) }
        await awaitQuiet()
    }

    // MARK: - Helpers

    private func clearPendingScreen() {
        state.activeScreenHostId = nil
        state.pendingScreenConfig = nil
        state.pendingScreenMailbox = nil
    }

    private func stopSessionOnly(hostId: String) {
        serialized { [weak self] in
            guard let self, let conn = manager?.connections[hostId] else { return }
            await run(conn.apply(.stopRequested), on: conn)
            manager?.publishSessionHosts()
        }
    }

    private func convergeAll(_ desired: [String: [MoonlightPadRequest]]) async {
        guard let manager else { return }
        var activeDesired = desired
        if let screenId = state.activeScreenHostId, activeDesired[screenId] == nil {
            activeDesired[screenId] = []
        }
        for (hostId, pads) in activeDesired.sorted(by: { $0.key < $1.key })
            where !pads.isEmpty || hostId == state.activeScreenHostId
        {
            await convergeHost(hostId, pads)
        }
        let wanted = Set(activeDesired.filter { !$0.value.isEmpty || $0.key == state.activeScreenHostId }.keys)
        for hostId in manager.connections.keys.sorted() where !wanted.contains(hostId) {
            await releaseHost(hostId)
        }
        manager.publishSessionHosts()
    }

    private func convergeHost(_ hostId: String, _ pads: [MoonlightPadRequest]) async {
        guard let manager, !state.userDisconnectedHostIds.contains(hostId), let host = manager.hostFor(hostId) else { return }
        let conn = manager.findOrCreate(host)
        conn.updateHost(host)
        let wanted = Set(pads.map(\.slotId))
        for pad in conn.pads where !wanted.contains(pad.slotId) {
            _ = conn.releasePad(pad.slotId)
        }
        let wantedCount = hostId == state.activeScreenHostId ? max(1, wanted.count) : wanted.count
        if state.pendingRenegotiateHostId == hostId, hostId == state.activeScreenHostId {
            state.pendingRenegotiateHostId = nil
            await renegotiateHostStream(conn, host: host, pads: pads)
            return
        }
        switch moonlightConverge(phase: conn.phase, wantedPads: wantedCount) {
        case .wait:
            break
        case .open:
            placePads(conn, host, pads)
            state.attempts[host.id] = MoonlightSessionAttempt()
            await run(conn.apply(.startRequested), on: conn)
        case .announce:
            placePads(conn, host, pads)
            attachScreenMediaIfPending(conn)
        case .release, .cancel:
            await releaseHost(hostId)
        }
    }

    private func releaseHost(_ hostId: String) async {
        guard let conn = manager?.connections[hostId] else { return }
        state.attempts[hostId]?.lastPadLeftLive = conn.isStreaming
        for pad in conn.pads {
            _ = conn.releasePad(pad.slotId)
        }
        await run(conn.apply(.stopRequested), on: conn)
    }

    func placePads(_ conn: MoonlightConnection, _ host: MoonlightHost, _ pads: [MoonlightPadRequest]) {
        for pad in pads {
            switch MoonlightPadRules.placement(held: conn.pad(for: pad.slotId)?.announced, wanted: pad.announced) {
            case .acquire:
                if conn.acquirePad(pad.slotId, as: pad.announced) == nil {
                    manager?.events.send(.hostFull(host))
                }
            case .reannounce:
                _ = conn.reannouncePad(pad.slotId, as: pad.announced)
            case .keep:
                break
            }
        }
    }
}

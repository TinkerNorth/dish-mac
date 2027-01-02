// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Owns Satellite exponential backoff reconnect scheduling, disconnect memory,
/// sleep/wake reconnect sweeps, reconcile convergence, and sign-off extracted
/// from `WifiConnectionManager`.
@MainActor
final class SatelliteReconnectScheduler {

    private let clock: any ClockPort
    var retry: [String: SatelliteRetryState] = [:]
    var retryTasks: [String: Task<Void, Never>] = [:]
    var userDisconnectedIds: Set<String> = []
    weak var manager: WifiConnectionManager?

    init(clock: any ClockPort = SystemClock()) {
        self.clock = clock
    }

    static func nowMs() -> Int64 {
        Int64((SystemClock().uptimeSeconds() * 1000.0).rounded())
    }

    func nowMs() -> Int64 {
        Int64((clock.uptimeSeconds() * 1000.0).rounded())
    }

    func isRetryScheduled(for id: String) -> Bool {
        (retry[id]?.nextRetryAtMs ?? 0) > 0
    }

    func makeHooks(id: String) -> SessionHooks {
        var hooks = SessionHooks()
        hooks.onDead = { [weak self] in self?.handleDead(id) }
        hooks.onClose = { [weak self] reasonByte in self?.handleClose(id, reasonByte: reasonByte) }
        hooks.reconcile = { [weak self] in self?.startReconcile(id) }
        return hooks
    }

    func handleDead(_ id: String) {
        guard let conn = manager?.connections[id] else { return }
        conn.parkStaleAwaitingRetry()
        scheduleRetry(id)
    }

    func handleClose(_ id: String, reasonByte: UInt8) {
        guard let manager, let conn = manager.connections[id] else { return }
        let reason = CloseReason(rawValue: reasonByte)
        conn.setLastCloseReason(reason)
        switch closeAction(forReasonByte: reasonByte) {
        case .dropKeyAndStale:
            manager.authAndDiag.handleTerminalAuth(id, loud: true)
        case .stayDown:
            conn.markDisconnected()
            suppressRetry(id)
            if reason == .kicked {
                let name = conn.server.name.isEmpty ? conn.server.ip : conn.server.name
                manager.events.send(.failure(.kickedByHost(pcName: name)))
            }
        case .backoffRetry:
            conn.parkStaleAwaitingRetry()
            scheduleRetry(id)
        }
    }

    func runReconcile(_ conn: WifiConnection) async {
        guard let manager else { return }
        guard conn.hasLiveSession, let connectionId = conn.connectionId else {
            conn.setReconcileInFlight(false)
            return
        }
        let server = conn.server
        let proof = await manager.authAndDiag.proofFor(conn.id)
        let view = await manager.http.getSession(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: manager.deviceId,
            hmacProof: proof
        )
        conn.setReconcileInFlight(false)
        if view.unauthorized || view.verdict == .unauthorized {
            manager.authAndDiag.handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard view.reachable, conn.hasLiveSession else { return }
        await converge(conn, to: view, server: server)
    }

    func scheduleRetry(_ id: String) {
        guard let manager else { return }
        var state = retry[id] ?? SatelliteRetryState()
        if state.suppressed {
            return
        }
        state.attempt += 1
        let delayMs = backoffDelayMs(attempt: state.attempt)
        state.nextRetryAtMs = nowMs() + Int64(delayMs)
        retry[id] = state
        manager.retryChanged.send()
        retryTasks[id]?.cancel()
        retryTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            fireRetry(id)
        }
    }

    func suppressRetry(_ id: String) {
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        retry[id] = SatelliteRetryState(attempt: 0, nextRetryAtMs: 0, suppressed: true)
        manager?.retryChanged.send()
    }

    func clearRetry(_ id: String) {
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        if retry.removeValue(forKey: id) != nil {
            manager?.retryChanged.send()
        }
    }

    func autoReconnectAll() {
        guard let manager else { return }
        let now = nowMs()
        let leftAlone = userDisconnectedIds.union(manager.store.refusals)
        for remembered in manager.store.remembered() where isResting(remembered.id) {
            if leftAlone.contains(remembered.id) {
                continue
            }
            if let throttle = retry[remembered.id], throttle.suppressed || now < throttle.nextRetryAtMs {
                continue
            }
            manager.connect(to: remembered.toDiscovered(), intent: .autoReconnect)
        }
    }

    func closeSessionsForSleep() {
        guard let manager else { return }
        for id in manager.connections.values.filter(\.hasSession).map(\.id).sorted() {
            manager.closeForSleep(id: id)
        }
    }

    func resumeAfterWake() {
        for (id, state) in retry where !state.suppressed {
            clearRetry(id)
        }
        autoReconnectAll()
    }

    func signOff(
        _ id: String,
        endpoint: SatelliteEndpoint?,
        close: SatelliteSessionClose?,
        stopScreenDelta: ScreenWriteDelta? = nil
    ) async {
        guard let manager else { return }
        let proof = await manager.authAndDiag.proofFor(id)
        if let delta = stopScreenDelta, let endpoint, !proof.isEmpty {
            _ = await manager.http.screen.postScreen(
                ip: endpoint.ip,
                port: endpoint.httpPort,
                deviceId: manager.deviceId,
                hmacProof: proof,
                delta: delta
            )
        }
        if let endpoint, !proof.isEmpty {
            let did = manager.deviceId
            let http = manager.http
            Task.detached(priority: .utility) {
                await http.control.unpair(ip: endpoint.ip, port: endpoint.httpPort, deviceId: did, hmacProof: proof)
            }
        }
        if let close {
            manager.sendClose(close, proof: proof)
        }
        manager.store.forgetKey(for: id)
    }

    private func isResting(_ id: String) -> Bool {
        guard let existing = manager?.connections[id] else { return true }
        return existing.state == .idle || existing.state == .stale
    }

    private func startReconcile(_ id: String) {
        guard let conn = manager?.connections[id] else { return }
        conn.setReconcileInFlight(true)
        Task { await runReconcile(conn) }
    }

    private func converge(_ conn: WifiConnection, to view: SessionViewDto, server: DiscoveredServer) async {
        guard let manager else { return }
        let applied = view.controllers.map {
            AppliedSlot(
                ctrlIdx: UInt8(truncatingIfNeeded: $0.ctrlIdx),
                appliedType: UInt8(truncatingIfNeeded: $0.appliedType),
                active: $0.active
            )
        }
        if appliedMatchesDesired(desired: conn.desiredSlots(), applied: applied) {
            conn.setLastAppliedEpoch(view.epoch)
            if view.screenPresent {
                conn.setScreenGrant(view.screen, present: true)
                if view.screen.granted {
                    manager.store.markScreenGranted(for: conn.id)
                } else {
                    manager.store.markScreenRevoked(for: conn.id)
                }
            }
            if view.mouseControl.granted != conn.wantsMouseControl {
                await manager.sessionCoordinator.rekeySession(conn)
            }
            return
        }
        conn.markDisconnected()
        conn.markConnecting()
        await manager.sessionCoordinator.openSession(conn: conn, server: server, intent: .retryAfterDeath)
    }

    private func fireRetry(_ id: String) {
        retryTasks[id] = nil
        guard retry[id]?.suppressed != true,
              let conn = manager?.connections[id],
              conn.state == .idle || conn.state == .stale else
        {
            return
        }
        manager?.connect(to: conn.server, intent: .retryAfterDeath)
    }
}

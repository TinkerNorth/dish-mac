// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore

/// Owns `WifiConnection` pool observation, `0x0018 SCREEN_STATE` / grant / session-mode /
/// clipboard callbacks, epoch-ordered `GET`/`POST /api/screen` convergence, and orphan cleanup.
@MainActor
final class ScreenConnectionBridge {

    struct Callbacks {
        let onRefreshNeeded: @MainActor (String) async -> Void
        let onEnteredLiveGranted: @MainActor (String) async -> Void
        let onLeftLiveSession: @MainActor (String) -> Void
        let onGrantRevoked: @MainActor (String) -> Void
        let onLinkIdleOrStale: @MainActor (String) -> Void
        let onSessionModeChanged: @MainActor (String, SessionModePacket) -> Void
        let onClipboardText: @MainActor (String, String) -> Void
        let onSyncAccess: @MainActor (String, WifiConnection) -> Void
        let onConnectionRemoved: @MainActor (String) -> Void
        let onRefreshRememberedGrants: @MainActor () -> Void
    }

    private var observedConnections: [String: ObservedConnectionState] = [:]
    private var connectionObservers: [String: (instance: ObjectIdentifier, token: AnyCancellable)] = [:]
    private var clipboardAssemblers: [String: ClipboardChunkAssembler] = [:]
    private var lastAppliedScreenEpoch: [String: UInt32] = [:]
    private var lastOrphanCleanupEpoch: [String: UInt32] = [:]
    private var writeInFlightCount: [String: Int] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {}

    func start(
        wifi: WifiConnectionManager,
        grants: any ScreenGrantRepository,
        callbacks: Callbacks
    ) {
        wifi.connectionsPublisher
            .sink { [weak self] pool in
                self?.wireConnections(pool, grants: grants, callbacks: callbacks)
            }
            .store(in: &cancellables)
        wireConnections(wifi.connections, grants: grants, callbacks: callbacks)
    }

    func stop() {
        cancellables.removeAll()
        connectionObservers.removeAll()
        observedConnections.removeAll()
        clipboardAssemblers.removeAll()
        lastAppliedScreenEpoch.removeAll()
        lastOrphanCleanupEpoch.removeAll()
        writeInFlightCount.removeAll()
    }

    func clearEpochs(for id: String) {
        lastAppliedScreenEpoch.removeValue(forKey: id)
        lastOrphanCleanupEpoch.removeValue(forKey: id)
    }

    func shouldAcceptEpoch(_ epoch: UInt32, for id: String) -> Bool {
        if let lastEpoch = lastAppliedScreenEpoch[id], epoch < lastEpoch {
            return false
        }
        lastAppliedScreenEpoch[id] = epoch
        return true
    }

    func beginWrite(for id: String) {
        writeInFlightCount[id, default: 0] += 1
    }

    func endWrite(for id: String) {
        let remaining = (writeInFlightCount[id] ?? 1) - 1
        writeInFlightCount[id] = remaining > 0 ? remaining : nil
    }

    func orphanCleanupDeltaIfNeeded(
        state: ScreenStateResponse,
        for id: String,
        heldViewerTagHex: String?
    ) -> ScreenWriteDelta? {
        guard writeInFlightCount[id, default: 0] == 0,
              lastOrphanCleanupEpoch[id] != state.epoch,
              ScreenDecisions.isOrphanedSelfViewing(state: state, heldViewerTagHex: heldViewerTagHex),
              let cleanup = ScreenDecisions.orphanCleanupDelta(state: state) else
        {
            return nil
        }
        lastOrphanCleanupEpoch[id] = state.epoch
        return cleanup
    }

    private func wireConnections(
        _ pool: [String: WifiConnection],
        grants: any ScreenGrantRepository,
        callbacks: Callbacks
    ) {
        for (id, conn) in pool {
            wireConnectionCallbacks(id: id, conn: conn, grants: grants, callbacks: callbacks)
            let identity = ObjectIdentifier(conn)
            if connectionObservers[id]?.instance != identity {
                let token = conn.changed.sink { [weak self, weak conn] in
                    guard let self, let conn else { return }
                    handleConnectionObserved(id: id, conn: conn, callbacks: callbacks)
                }
                connectionObservers[id] = (identity, token)
            }
            handleConnectionObserved(id: id, conn: conn, callbacks: callbacks)
        }
        pruneRemovedConnections(validIds: Set(pool.keys), callbacks: callbacks)
        callbacks.onRefreshRememberedGrants()
    }

    private func wireConnectionCallbacks(
        id: String,
        conn: WifiConnection,
        grants: any ScreenGrantRepository,
        callbacks: Callbacks
    ) {
        conn.session.callbacks.onScreenStateNotice = { [weak self, weak conn] epoch in
            guard let self, let conn else { return }
            let lastRead = lastAppliedScreenEpoch[id] ?? conn.lastScreenEpoch
            if epoch != lastRead || lastAppliedScreenEpoch[id] == nil {
                Task { @MainActor in await callbacks.onRefreshNeeded(id) }
            }
        }
        conn.session.callbacks.onScreenGrantChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            handleConnectionObserved(id: id, conn: conn, callbacks: callbacks)
        }
        conn.session.callbacks.onSessionModeNotice = { packet in
            callbacks.onSessionModeChanged(id, packet)
        }
        conn.session.callbacks.onClipboardChunk = { [weak self] chunk in
            guard let self, grants.clipboardSyncEnabled(for: id) else { return }
            var assembler = clipboardAssemblers[id] ?? ClipboardChunkAssembler()
            if let text = assembler.ingest(chunk) {
                callbacks.onClipboardText(id, text)
            }
            clipboardAssemblers[id] = assembler
        }
    }

    private func handleConnectionObserved(id: String, conn: WifiConnection, callbacks: Callbacks) {
        callbacks.onSyncAccess(id, conn)
        callbacks.onRefreshRememberedGrants()
        let previous = observedConnections[id]
        let current = ObservedConnectionState(state: conn.state, screenGranted: conn.screenAccess.screenGranted)
        guard current != previous else { return }
        observedConnections[id] = current
        if isNewlyLiveGranted(previous: previous, current: current) {
            Task { @MainActor in await callbacks.onEnteredLiveGranted(id) }
        } else if isLiveLink(previous?.state), !isLiveLink(current.state) {
            clearEpochs(for: id)
            callbacks.onLeftLiveSession(id)
        } else if !current.screenGranted, previous?.screenGranted == true {
            callbacks.onGrantRevoked(id)
        } else if current.state == .idle || current.state == .stale, previous?.state == .linking {
            callbacks.onLinkIdleOrStale(id)
        }
    }

    private func pruneRemovedConnections(validIds: Set<String>, callbacks: Callbacks) {
        for staleId in Array(connectionObservers.keys) where !validIds.contains(staleId) {
            connectionObservers.removeValue(forKey: staleId)
            observedConnections.removeValue(forKey: staleId)
            clearEpochs(for: staleId)
            clipboardAssemblers.removeValue(forKey: staleId)
            callbacks.onConnectionRemoved(staleId)
        }
    }

    private func isLiveLink(_ state: SessionState?) -> Bool {
        state == .live || state == .faltering
    }

    private func isNewlyLiveGranted(
        previous: ObservedConnectionState?,
        current: ObservedConnectionState
    ) -> Bool {
        guard current.state == .live, current.screenGranted else { return false }
        return !(previous?.state == .live && previous?.screenGranted == true)
    }
}

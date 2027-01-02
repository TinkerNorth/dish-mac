// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Injectable Wake-on-LAN magic packet dispatch port.
package protocol WakePacketSending: Sendable {
    @discardableResult
    func sendMagicPacket(macAddress: String, ipAddress: String) -> Bool
}

/// Layer-3 non-`@Observable` coordinator owning Wake-on-LAN magic packets,
/// wake polling via injected `ClockPort` + `MainActorTicker`, Wake-and-Play
/// handoff (`MAC-P0-2`), remote sleep, and MAC / protocol preferences (D-101).
@MainActor
package final class WakeOnLanCoordinator {

    /// How long a PC gets to wake (D-116 / X-14), the time each probe of it waits included.
    static let wakeSeconds: TimeInterval = 90
    /// Elapsed wait before the card reassures the user with "Still waiting for the PC" (D-116).
    static let stillWaitingAfterSeconds: TimeInterval = 15

    private let store: ConnectionStore
    private let hub: ConnectionHub
    private let wifi: WifiConnectionManager
    private let moonlight: MoonlightConnectionManager
    private let screen: ScreenCoordinator
    private let connectionsStore: ConnectionsStore
    private let wakeSender: any WakePacketSending
    private let clock: any ClockPort
    private let ticker: any MainActorTicker

    var wakeTasks: [String: Task<Void, Never>] = [:]
    var pendingWakeAppByConnection: [String: String] = [:]
    private var wakeAttemptIds: [String: UUID] = [:]
    var onReconnect: (String) -> Void = { _ in }
    var onLaunchPlayAppNow: (String, String) -> Void = { _, _ in }

    init(
        store: ConnectionStore,
        hub: ConnectionHub,
        wifi: WifiConnectionManager,
        moonlight: MoonlightConnectionManager,
        screen: ScreenCoordinator,
        connectionsStore: ConnectionsStore,
        wakeSender: any WakePacketSending,
        clock: any ClockPort,
        ticker: any MainActorTicker
    ) {
        self.store = store
        self.hub = hub
        self.wifi = wifi
        self.moonlight = moonlight
        self.screen = screen
        self.connectionsStore = connectionsStore
        self.wakeSender = wakeSender
        self.clock = clock
        self.ticker = ticker
    }

    func cancelAll() {
        wakeAttemptIds.removeAll()
        for task in wakeTasks.values {
            task.cancel()
        }
        wakeTasks.removeAll()
        pendingWakeAppByConnection.removeAll()
        connectionsStore.wake.wakingIds.removeAll()
        connectionsStore.wake.stillWaitingIds.removeAll()
    }

    @discardableResult
    package func cancelWake(connectionId: String) -> Bool {
        wakeAttemptIds.removeValue(forKey: connectionId)
        let wasWaking = connectionsStore.wake.wakingIds.remove(connectionId) != nil
            || wakeTasks[connectionId] != nil
        wakeTasks.removeValue(forKey: connectionId)?.cancel()
        pendingWakeAppByConnection.removeValue(forKey: connectionId)
        connectionsStore.wake.stillWaitingIds.remove(connectionId)
        connectionsStore.wake.failedIds.remove(connectionId)
        return wasWaking
    }

    /// Clears a prior wake timeout (`Did not wake`) if the PC later answers
    /// online on its own, without auto-launching any expired queued app (D-116).
    func noteConnectionsUpdated(_ connections: [ConnectionSummary]) {
        guard !connectionsStore.wake.failedIds.isEmpty else { return }
        for summary in connections
            where connectionsStore.wake.failedIds.contains(summary.id)
            && (summary.live == .ready || summary.live == .connected || summary.live == .unstable)
        {
            connectionsStore.wake.failedIds.remove(summary.id)
        }
    }

    package func wakePc(connectionId: String, thenPlayAppId pendingAppId: String? = nil) {
        guard let summary = connectionsStore.connections.first(where: { $0.id == connectionId }),
              let mac = normalizeMacAddress(summary.macAddress ?? store.macAddress(for: connectionId)) else
        {
            return
        }
        if let pendingAppId {
            pendingWakeAppByConnection[connectionId] = pendingAppId
        }
        if connectionsStore.wake.wakingIds.contains(connectionId), wakeTasks[connectionId] != nil {
            return
        }
        connectionsStore.wake.failedIds.remove(connectionId)
        connectionsStore.wake.stillWaitingIds.remove(connectionId)
        connectionsStore.wake.wakingIds.insert(connectionId)
        _ = wakeSender.sendMagicPacket(macAddress: mac, ipAddress: summary.address)

        let attemptId = UUID()
        wakeAttemptIds[connectionId] = attemptId
        wakeTasks[connectionId]?.cancel()
        wakeTasks[connectionId] = Task { @MainActor [weak self] in
            guard let self else { return }
            let woke = await pollUntilAwake(
                connectionId: connectionId,
                address: summary.address,
                isMoonlight: summary.kind == .moonlight,
                attemptId: attemptId
            )
            guard !Task.isCancelled, wakeAttemptIds[connectionId] == attemptId else { return }
            wakeAttemptIds.removeValue(forKey: connectionId)
            connectionsStore.wake.wakingIds.remove(connectionId)
            connectionsStore.wake.stillWaitingIds.remove(connectionId)
            wakeTasks.removeValue(forKey: connectionId)
            let queuedAppId = pendingWakeAppByConnection.removeValue(forKey: connectionId)
            if woke {
                await completeWake(connectionId: connectionId, isMoonlight: summary.kind == .moonlight, appId: queuedAppId)
            } else {
                connectionsStore.wake.failedIds.insert(connectionId)
            }
        }
    }

    package func sleepPc(connectionId: String) {
        guard !ConnectionHub.isMoonlight(connectionId) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await screen.restGateway.sleepHost(for: connectionId)
        }
    }

    package func setMacAddress(_ mac: String?, for connectionId: String) {
        store.setMacAddress(mac, for: connectionId)
        hub.rebuild()
    }

    @discardableResult
    package func setPreferredProtocol(_ proto: HostProtocolKind?, for connectionId: String) -> String {
        for memberId in hub.machineMemberIds(for: connectionId) {
            store.setPreferredProtocol(proto, for: memberId)
        }
        hub.rebuild()
        return hub.resolvedConnectionId(for: connectionId)
    }

    private func completeWake(connectionId: String, isMoonlight: Bool, appId: String?) async {
        if isMoonlight {
            moonlight.clearUserDisconnected(connectionId)
            await moonlight.refreshHostOnWake(connectionId)
            if let appId {
                onLaunchPlayAppNow(connectionId, appId)
            } else {
                onReconnect(connectionId)
            }
            return
        }
        onReconnect(connectionId)
        guard let appId else { return }
        await awaitSatelliteReadyForPlay(connectionId: connectionId, timeoutSeconds: 10.0)
        onLaunchPlayAppNow(connectionId, appId)
    }

    private func awaitSatelliteReadyForPlay(connectionId: String, timeoutSeconds: TimeInterval) async {
        let deadline = clock.uptimeSeconds() + timeoutSeconds
        while clock.uptimeSeconds() < deadline, !Task.isCancelled {
            if let conn = wifi.connections[connectionId], conn.state == .live || conn.state == .stale {
                return
            }
            await ticker.sleep(seconds: 0.2)
        }
    }

    private func pollUntilAwake(
        connectionId: String,
        address: String,
        isMoonlight: Bool,
        attemptId: UUID
    ) async -> Bool {
        let start = clock.uptimeSeconds()
        let deadline = start + Self.wakeSeconds
        while clock.uptimeSeconds() < deadline, !Task.isCancelled, wakeAttemptIds[connectionId] == attemptId {
            if clock.uptimeSeconds() - start >= Self.stillWaitingAfterSeconds,
               !connectionsStore.wake.stillWaitingIds.contains(connectionId)
            {
                connectionsStore.wake.stillWaitingIds.insert(connectionId)
            }
            if let current = connectionsStore.connections.first(where: { $0.id == connectionId }),
               current.live == .connected || current.live == .ready
            {
                return true
            }
            if isMoonlight {
                let endpoint = moonlight.hostFor(connectionId)?.endpoint ?? MoonlightEndpoint(address: address)
                if await moonlight.plainServerInfo(endpoint) != nil {
                    return true
                }
            } else if !address.isEmpty {
                let port = wifi.connections[connectionId]?.server.httpPort
                    ?? CustomConnectionAddressParser.defaultSatelliteControlPort
                if await wifi.isSatelliteReachable(host: address, controlPort: port) {
                    return true
                }
            }
            await ticker.sleep(seconds: 1.0)
        }
        return false
    }
}

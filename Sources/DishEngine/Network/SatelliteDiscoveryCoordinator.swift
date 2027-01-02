// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns Satellite UDP `:9879` + `_satellite._udp.` mDNS discovery sweeps and
/// continuous foreground browsing extracted from `WifiConnectionManager`.
@MainActor
final class SatelliteDiscoveryCoordinator {

    let paths: SatelliteDiscoveryPaths
    private var activeScanTask: Task<Void, Never>?
    private var continuousBroadcastTask: Task<Void, Never>?
    private var continuousMdnsHandle: DiscoveryBrowseHandle?
    private var continuousActive = false
    private var liveBroadcastServers: [DiscoveredServer] = []
    private var liveMdnsServers: [DiscoveredServer] = []
    private var liveMdnsDenied = false
    private var liveBroadcastDenied = false

    weak var manager: WifiConnectionManager?

    init(paths: SatelliteDiscoveryPaths) {
        self.paths = paths
    }

    func clearLocalNetworkDenied() {
        manager?.setLocalNetworkDenied(false)
    }

    func startDiscovery(trigger: SatelliteScanTrigger = .user) {
        guard let manager, manager.markScanStarted() else { return }
        let paths = paths
        activeScanTask?.cancel()
        activeScanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let scan = await paths.scan()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                activeScanTask = nil
                adoptScan(scan, trigger: trigger, finishSweep: true)
            }
        }
    }

    func startContinuousDiscovery() {
        guard let manager, !continuousActive else { return }
        continuousActive = true
        manager.setDiscoveryActive(true)
        if let startMdns = paths.startMdns {
            startLiveContinuousDiscovery(startMdns: startMdns)
        } else {
            startScriptedContinuousDiscovery()
        }
    }

    func stopContinuousDiscovery(cancelExplicitScan: Bool = false) {
        guard continuousActive || cancelExplicitScan else { return }
        continuousActive = false
        continuousMdnsHandle?.cancel()
        continuousMdnsHandle = nil
        continuousBroadcastTask?.cancel()
        continuousBroadcastTask = nil
        if cancelExplicitScan {
            activeScanTask?.cancel()
            activeScanTask = nil
        }
        liveBroadcastServers = []
        liveMdnsServers = []
        liveMdnsDenied = false
        liveBroadcastDenied = false
        manager?.setDiscoveryActive(false)
        if activeScanTask == nil {
            manager?.setScanning(false)
        }
    }

    private func startLiveContinuousDiscovery(
        startMdns: @escaping @Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle
    ) {
        guard let manager else { return }
        continuousMdnsHandle = startMdns { [weak self] servers, denied in
            Task { @MainActor [weak self] in self?.handleLiveMdnsUpdate(servers, denied: denied) }
        }
        let needsImmediateSweep = !manager.isScanning
        if needsImmediateSweep {
            manager.setScanning(true)
        }
        let paths = paths
        continuousBroadcastTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if needsImmediateSweep {
                await runContinuousBroadcastTick(paths: paths, finishSweep: true)
            }
            while !Task.isCancelled, continuousActive {
                try? await Task.sleep(nanoseconds: paths.probeIntervalNs)
                guard !Task.isCancelled, continuousActive else { break }
                await runContinuousBroadcastTick(paths: paths, finishSweep: false)
            }
        }
    }

    private func startScriptedContinuousDiscovery() {
        guard let manager else { return }
        let needsImmediateSweep = !manager.isScanning
        if needsImmediateSweep {
            manager.setScanning(true)
        }
        let paths = paths
        continuousBroadcastTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if needsImmediateSweep {
                await runScriptedContinuousTick(paths: paths, finishSweep: true)
            }
            while !Task.isCancelled, continuousActive {
                try? await Task.sleep(nanoseconds: paths.probeIntervalNs)
                guard !Task.isCancelled, continuousActive else { break }
                await runScriptedContinuousTick(paths: paths, finishSweep: false)
            }
        }
    }

    private func runContinuousBroadcastTick(paths: SatelliteDiscoveryPaths, finishSweep: Bool) async {
        async let broadcast = runDetachedCancellable(priority: .utility) { await paths.broadcast() }
        async let refused = runDetachedCancellable(priority: .utility) { await paths.checkDenied() }
        let (servers, denied) = await (broadcast, refused)
        guard !Task.isCancelled, continuousActive else { return }
        liveBroadcastServers = servers
        liveBroadcastDenied = denied
        adoptContinuousMerge(finishSweep: finishSweep)
        if denied {
            stopForDenial()
        }
    }

    private func runScriptedContinuousTick(paths: SatelliteDiscoveryPaths, finishSweep: Bool) async {
        let scan = await runDetachedCancellable(priority: .userInitiated) { await paths.scan() }
        guard !Task.isCancelled, continuousActive else { return }
        adoptScan(scan, trigger: .pageOpened, finishSweep: finishSweep)
        if scan.localNetworkDenied {
            stopForDenial()
        }
    }

    private func runDetachedCancellable<T: Sendable>(
        priority: TaskPriority,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        let task = Task.detached(priority: priority) { await operation() }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func handleLiveMdnsUpdate(_ servers: [DiscoveredServer], denied: Bool) {
        guard continuousActive else { return }
        liveMdnsServers = servers
        liveMdnsDenied = denied
        adoptContinuousMerge(finishSweep: false)
        if denied {
            stopForDenial()
        }
    }

    private func stopForDenial() {
        guard let manager else { return }
        let denied = liveMdnsDenied || liveBroadcastDenied || manager.localNetworkDenied
        stopContinuousDiscovery()
        if denied != manager.localNetworkDenied {
            manager.publishScan([], localNetworkDenied: denied, finishSweep: true)
        }
    }

    private func adoptContinuousMerge(finishSweep: Bool) {
        let scan = SatelliteScanResult(
            broadcast: liveBroadcastServers,
            mdns: liveMdnsServers,
            localNetworkDenied: liveMdnsDenied || liveBroadcastDenied
        )
        adoptScan(scan, trigger: .pageOpened, finishSweep: finishSweep)
    }

    private func adoptScan(_ scan: SatelliteScanResult, trigger: SatelliteScanTrigger, finishSweep: Bool) {
        guard let manager else { return }
        let merged = scan.merged
        if finishSweep || merged != manager.discoveredServers || scan.localNetworkDenied != manager.localNetworkDenied {
            let summary = "broadcast=\(scan.broadcast.count) mdns=\(scan.mdns.count) merged=\(merged.count)"
                + " localNetworkDenied=\(scan.localNetworkDenied)"
            WifiConnectionManager.discoveryLog.info("discovery scan: \(summary, privacy: .public)")
        }
        manager.store.refreshFromDiscovery(merged)
        collapseLegacyPooledGhosts(for: merged, on: manager)
        manager.publishScan(merged, localNetworkDenied: scan.localNetworkDenied, finishSweep: finishSweep)
        for server in merged {
            guard let conn = manager.connections[server.id], conn.state == .idle else { continue }
            conn.updateServer(server)
        }
        if trigger == .user, let failure = scan.failure {
            manager.events.send(.failure(failure))
        }
    }

    /// Removes idle/stale legacy `wifi:<ip>:<port>` pool entries once a scan supplies
    /// the machine's stable `mid:` identity at the same IP and UDP port (`MAC-31`).
    private func collapseLegacyPooledGhosts(for discovered: [DiscoveredServer], on manager: WifiConnectionManager) {
        for server in discovered where !server.machineId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ghostIds = manager.connections.compactMap { id, conn -> String? in
                guard id != server.id,
                      conn.server.machineId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      conn.server.ip == server.ip,
                      conn.server.udpPort == server.udpPort,
                      !conn.hasLiveSession else { return nil }
                return id
            }
            for ghostId in ghostIds {
                manager.movePairingGap(from: ghostId, to: server.id)
                manager.reconnectScheduler.clearRetry(ghostId)
                manager.removePooled(id: ghostId)
            }
        }
    }
}

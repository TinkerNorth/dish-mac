// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension WifiConnectionManager {

    /// The LAN as one call: the legacy UDP beacon, the Bonjour browse and the
    /// local-network probe in parallel, plus continuous browse & periodic probe
    /// hooks for foreground discovery (D-83). Tests script a LAN via `scan`.
    struct DiscoveryPaths {
        static let defaultProbeIntervalNs: UInt64 = 12_000_000_000

        let scan: @Sendable () async -> ScanResult
        let broadcast: @Sendable () async -> [DiscoveredServer]
        let startMdns: (@Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle)?
        let checkDenied: @Sendable () async -> Bool
        let probeIntervalNs: UInt64

        init(
            scan: @escaping @Sendable () async -> ScanResult,
            broadcast: (@Sendable () async -> [DiscoveredServer])? = nil,
            startMdns: (@Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle)? = nil,
            checkDenied: (@Sendable () async -> Bool)? = nil,
            probeIntervalNs: UInt64 = DiscoveryPaths.defaultProbeIntervalNs
        ) {
            self.scan = scan
            self.broadcast = broadcast ?? { await scan().broadcast }
            self.startMdns = startMdns
            self.checkDenied = checkDenied ?? { await scan().localNetworkDenied }
            self.probeIntervalNs = probeIntervalNs
        }

        static let live = DiscoveryPaths(
            scan: {
                async let broadcast = LANDiscovery.discoverAsync()
                async let mdns = MdnsBrowser.discover()
                async let refused = LocalNetworkProbe.isDenied()
                return await ScanResult(broadcast: broadcast, mdns: mdns, localNetworkDenied: refused)
            },
            broadcast: {
                await LANDiscovery.discoverAsync()
            },
            startMdns: { onUpdate in
                MdnsBrowser.browseContinuously(onUpdate: onUpdate)
            },
            checkDenied: {
                await LocalNetworkProbe.isDenied()
            }
        )
    }

    /// Who asked for a scan. Only the user's own scan says it heard nothing;
    /// the one after a wake re-homes what it hears and stays quiet, and the
    /// one a page runs as it opens lets its empty state speak instead.
    enum ScanTrigger {
        case user
        case wake
        case pageOpened
    }

    func clearLocalNetworkDenied() {
        setLocalNetworkDenied(false)
    }

    /// Run a single explicit discovery sweep and adopt what it heard.
    func startDiscovery(trigger: ScanTrigger = .user) {
        guard markScanStarted() else { return }
        let paths = discovery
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

    /// Start live continuous `_satellite._udp.` mDNS browsing and periodic
    /// UDP `:9879` probes while foregrounded and permitted (D-83.1).
    func startContinuousDiscovery() {
        guard !continuousActive else { return }
        continuousActive = true
        setDiscoveryActive(true)
        if let startMdns = discovery.startMdns {
            startLiveContinuousDiscovery(startMdns: startMdns)
        } else {
            startScriptedContinuousDiscovery()
        }
    }

    /// Stop live Bonjour browsing and periodic UDP sweeps immediately.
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
        setDiscoveryActive(false)
        if activeScanTask == nil {
            setScanning(false)
        }
    }

    private func startLiveContinuousDiscovery(
        startMdns: @escaping @Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle
    ) {
        continuousMdnsHandle = startMdns { [weak self] servers, denied in
            Task { @MainActor [weak self] in
                self?.handleLiveMdnsUpdate(servers, denied: denied)
            }
        }
        let needsImmediateSweep = !isScanning
        if needsImmediateSweep {
            setScanning(true)
        }
        let paths = discovery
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
        let needsImmediateSweep = !isScanning
        if needsImmediateSweep {
            setScanning(true)
        }
        let paths = discovery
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

    private func runContinuousBroadcastTick(paths: DiscoveryPaths, finishSweep: Bool) async {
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

    private func runScriptedContinuousTick(paths: DiscoveryPaths, finishSweep: Bool) async {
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
        let task = Task.detached(priority: priority) {
            await operation()
        }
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
        let denied = liveMdnsDenied || liveBroadcastDenied || localNetworkDenied
        stopContinuousDiscovery()
        if denied != localNetworkDenied {
            publishScan([], localNetworkDenied: denied, finishSweep: true)
        }
    }

    private func adoptContinuousMerge(finishSweep: Bool) {
        let scan = ScanResult(
            broadcast: liveBroadcastServers,
            mdns: liveMdnsServers,
            localNetworkDenied: liveMdnsDenied || liveBroadcastDenied
        )
        adoptScan(scan, trigger: .pageOpened, finishSweep: finishSweep)
    }

    /// Both discovery paths' raw results, merged lazily by stable id, and
    /// whether macOS refused this app the local network while they ran.
    struct ScanResult {
        let broadcast: [DiscoveredServer]
        let mdns: [DiscoveredServer]
        let localNetworkDenied: Bool

        init(broadcast: [DiscoveredServer], mdns: [DiscoveredServer], localNetworkDenied: Bool = false) {
            self.broadcast = broadcast
            self.mdns = mdns
            self.localNetworkDenied = localNetworkDenied
        }

        init(broadcast: [DiscoveredServer], mdns: BonjourScan.Outcome<DiscoveredServer>, localNetworkDenied: Bool) {
            self.init(
                broadcast: broadcast,
                mdns: mdns.found,
                localNetworkDenied: localNetworkDenied || mdns.localNetworkDenied
            )
        }

        var merged: [DiscoveredServer] {
            mergeDiscovered(broadcast: broadcast, mdns: mdns)
        }

        /// What the scan tells the user: a refusal first, since nothing heard
        /// can be reached; else that nothing answered; nil when something was
        /// heard on an open network.
        var failure: ConnectionFailure? {
            if localNetworkDenied {
                return .localNetworkDenied
            }
            return merged.isEmpty ? .noServersFound : nil
        }
    }

    /// Publish a finished scan, re-home remembered satellites whose address
    /// moved, and point idle pool entries at their current endpoint.
    private func adoptScan(_ scan: ScanResult, trigger: ScanTrigger, finishSweep: Bool) {
        let merged = scan.merged
        if finishSweep || merged != discoveredServers || scan.localNetworkDenied != localNetworkDenied {
            let summary = "broadcast=\(scan.broadcast.count) mdns=\(scan.mdns.count) merged=\(merged.count)"
                + " localNetworkDenied=\(scan.localNetworkDenied)"
            Self.discoveryLog.info("discovery scan: \(summary, privacy: .public)")
        }
        publishScan(merged, localNetworkDenied: scan.localNetworkDenied, finishSweep: finishSweep)
        store.refreshFromDiscovery(merged)
        rehomeIdleConnections(to: merged)
        let userAsked = trigger == .user
        if userAsked, let failure = scan.failure {
            events.send(.failure(failure))
        }
    }

    private func rehomeIdleConnections(to merged: [DiscoveredServer]) {
        for server in merged {
            guard let conn = connections[server.id], conn.state == .idle else { continue }
            conn.updateServer(server)
        }
    }
}

/// Merge the two discovery paths by stable id, tagging each server's source.
/// A server heard on both paths becomes `.both`. Name-sorted.
func mergeDiscovered(broadcast: [DiscoveredServer], mdns: [DiscoveredServer]) -> [DiscoveredServer] {
    var byId: [String: DiscoveredServer] = [:]
    for var server in broadcast {
        server.source = .broadcast
        byId[server.id] = server
    }
    for var server in mdns {
        let heardOnBothPaths = byId[server.id] != nil
        server.source = heardOnBothPaths ? .both : .mdns
        byId[server.id] = server
    }
    return byId.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
}

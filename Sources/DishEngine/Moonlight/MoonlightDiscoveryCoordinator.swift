// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns `_nvstream._tcp.` Bonjour sweeps, continuous discovery lifecycle, and
/// manual host add extracted from `MoonlightConnectionManager`.
@MainActor
final class MoonlightDiscoveryCoordinator {

    private let discoverOutcome: () async -> BonjourScan.Outcome<MoonlightHost>
    private let startContinuousBrowse: ((@escaping @Sendable ([MoonlightHost], Bool) -> Void) -> DiscoveryBrowseHandle)?
    private let probeIntervalNs: UInt64
    private var scanTask: Task<Void, Never>?
    private var continuousTask: Task<Void, Never>?
    private var continuousHandle: DiscoveryBrowseHandle?
    private var continuousActive = false
    private var liveMdnsHosts: [MoonlightHost] = []

    weak var manager: MoonlightConnectionManager?

    init(
        discoverOutcome: @escaping () async -> BonjourScan.Outcome<MoonlightHost>,
        startContinuousBrowse: ((@escaping @Sendable ([MoonlightHost], Bool) -> Void) -> DiscoveryBrowseHandle)?,
        probeIntervalNs: UInt64
    ) {
        self.discoverOutcome = discoverOutcome
        self.startContinuousBrowse = startContinuousBrowse
        self.probeIntervalNs = probeIntervalNs
    }

    func runDiscoverOutcome() async -> BonjourScan.Outcome<MoonlightHost> {
        await discoverOutcome()
    }

    func startDiscovery(onUserDenied: (@MainActor () -> Void)? = nil) {
        guard let manager, !manager.isScanning else { return }
        manager.setDiscoveryScanning(true)
        lookForUnpairedHosts()
        let discoverOutcome = discoverOutcome
        scanTask?.cancel()
        scanTask = Task { @MainActor [weak self] in
            let outcome = await discoverOutcome()
            guard !Task.isCancelled, let self, let manager = self.manager else { return }
            scanTask = nil
            manager.setLocalNetworkDenied(outcome.localNetworkDenied)
            finishScan(outcome.found, finishSweep: true)
            if outcome.localNetworkDenied {
                stopContinuousDiscovery()
                onUserDenied?()
            }
        }
    }

    func startContinuousDiscovery() {
        guard let manager, !continuousActive else { return }
        continuousActive = true
        manager.setDiscoveryActiveState(true)
        manager.setDiscoveryScanning(true)
        lookForUnpairedHosts()
        if let startBrowse = startContinuousBrowse {
            continuousHandle = startBrowse { [weak self] hosts, denied in
                Task { @MainActor [weak self] in self?.handleLiveBrowseUpdate(hosts, denied: denied) }
            }
            return
        }
        startFallbackPollingDiscovery()
    }

    func stopContinuousDiscovery(cancelExplicitScan: Bool = false) {
        guard continuousActive || cancelExplicitScan else { return }
        continuousActive = false
        continuousHandle?.cancel()
        continuousHandle = nil
        continuousTask?.cancel()
        continuousTask = nil
        if cancelExplicitScan {
            scanTask?.cancel()
            scanTask = nil
        }
        liveMdnsHosts = []
        manager?.setDiscoveryActiveState(false)
        if scanTask == nil {
            manager?.setDiscoveryScanning(false)
        }
    }

    func addManualHost(_ address: String) {
        Task { @MainActor [weak self] in await self?.addManual(address) }
    }

    private func addManual(_ address: String) async {
        guard let manager else { return }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let info = await manager.prober.plainServerInfo(MoonlightEndpoint(address: trimmed)) else {
            manager.events.send(.noHostAnswered(address: trimmed))
            return
        }
        let resolved = ManualAddressDeduplication.resolveMoonlightHost(
            typedAddress: trimmed,
            httpPort: MoonlightProtocol.httpPort,
            httpsPort: MoonlightProtocol.httpsPort,
            info: info,
            remembered: manager.store.hosts(),
            discovered: manager.discoveredHosts
        )
        let host = resolved.host
        manager.mergeDiscovered(host)
        manager.memory.rememberInterest(host)
        manager.memory.keepFirstUniqueId(host.id, info)
    }

    /// No browse finds a host whose address was typed in, and nothing else asks for one that is not paired. Its
    /// answer lists it and its silence takes it off again, unless a browse finds it: then the browse decides.
    private func lookForUnpairedHosts() {
        guard let manager else { return }
        for record in manager.store.hosts() where !record.paired && !record.refused {
            Task { @MainActor [weak manager] in
                guard let manager else { return }
                let answered = await manager.prober.plainServerInfo(record.host.endpoint) != nil
                guard manager.store.host(id: record.id)?.paired == false else { return }
                let listed = manager.discoveredHosts.first { $0.id == record.id }
                if answered, listed == nil {
                    var host = record.host
                    host.manual = true
                    manager.mergeDiscovered(host)
                } else if !answered, listed?.manual == true {
                    manager.discoveredHosts.removeAll { $0.id == record.id }
                }
            }
        }
    }

    private func startFallbackPollingDiscovery() {
        let discoverOutcome = discoverOutcome
        let interval = probeIntervalNs
        continuousTask = Task { @MainActor [weak self] in
            guard let self, let manager else { return }
            let initial = await discoverOutcome()
            guard !Task.isCancelled, continuousActive else { return }
            manager.setLocalNetworkDenied(initial.localNetworkDenied)
            finishScan(initial.found, finishSweep: true)
            if initial.localNetworkDenied {
                stopContinuousDiscovery()
                return
            }
            while !Task.isCancelled, continuousActive {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, continuousActive else { break }
                let polled = await discoverOutcome()
                guard !Task.isCancelled, continuousActive else { break }
                manager.setLocalNetworkDenied(polled.localNetworkDenied)
                finishScan(polled.found, finishSweep: false)
                if polled.localNetworkDenied {
                    stopContinuousDiscovery()
                    break
                }
            }
        }
    }

    private func handleLiveBrowseUpdate(_ hosts: [MoonlightHost], denied: Bool) {
        guard let manager, continuousActive else { return }
        if denied {
            manager.setLocalNetworkDenied(true)
            stopContinuousDiscovery()
            return
        }
        manager.setLocalNetworkDenied(false)
        if scanTask == nil {
            manager.setDiscoveryScanning(false)
        }
        liveMdnsHosts = hosts
        let manualHosts = manager.discoveredHosts.filter(\.manual)
        let byId = Dictionary(manualHosts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let mergedManual = byId.values.filter { manual in
            !hosts.contains { ManualAddressDeduplication.sameMoonlightHost($0, manual) }
        }
        manager.setDiscoveredIfChanged(mergedManual + hosts)
    }

    private func finishScan(_ found: [MoonlightHost], finishSweep: Bool) {
        guard let manager else { return }
        let merged = manager.discoveredHosts.filter { old in
            !found.contains { ManualAddressDeduplication.sameMoonlightHost($0, old) }
        } + found
        manager.setDiscoveredIfChanged(merged)
        if finishSweep {
            manager.setDiscoveryScanning(false)
        }
    }
}

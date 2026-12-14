// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension MoonlightConnectionManager {

    /// Browse for hosts and MERGE the answer into what is already known: one
    /// mDNS miss must not erase every host that was only ever discovered,
    /// and a binding pointing at one with it.
    func startDiscovery(onUserDenied: (@MainActor () -> Void)? = nil) {
        guard !isScanning else { return }
        setDiscoveryScanning(true)
        let discoverOutcome = discoverOutcome
        scanTask?.cancel()
        scanTask = Task { @MainActor [weak self] in
            let outcome = await discoverOutcome()
            guard !Task.isCancelled, let self else { return }
            scanTask = nil
            setLocalNetworkDenied(outcome.localNetworkDenied)
            finishScan(outcome.found, finishSweep: true)
            if outcome.localNetworkDenied {
                stopContinuousDiscovery()
                onUserDenied?()
            }
        }
    }

    /// Run continuous `_nvstream._tcp.` foreground discovery while permitted (D-83.1).
    func startContinuousDiscovery() {
        guard !continuousActive else { return }
        continuousActive = true
        setDiscoveryActiveState(true)
        setDiscoveryScanning(true)
        if let startBrowse = startContinuousBrowse {
            continuousHandle = startBrowse { [weak self] hosts, denied in
                Task { @MainActor [weak self] in
                    self?.handleLiveBrowseUpdate(hosts, denied: denied)
                }
            }
            return
        }
        startFallbackPollingDiscovery()
    }

    /// Cancel live Bonjour browsing and periodic polling immediately.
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
        setDiscoveryActiveState(false)
        if scanTask == nil {
            setDiscoveryScanning(false)
        }
    }

    private func startFallbackPollingDiscovery() {
        let discoverOutcome = discoverOutcome
        let interval = probeIntervalNs
        continuousTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let initial = await discoverOutcome()
            guard !Task.isCancelled, continuousActive else { return }
            setLocalNetworkDenied(initial.localNetworkDenied)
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
                setLocalNetworkDenied(polled.localNetworkDenied)
                finishScan(polled.found, finishSweep: false)
                if polled.localNetworkDenied {
                    stopContinuousDiscovery()
                    break
                }
            }
        }
    }

    private func handleLiveBrowseUpdate(_ hosts: [MoonlightHost], denied: Bool) {
        guard continuousActive else { return }
        if denied {
            setLocalNetworkDenied(true)
            stopContinuousDiscovery()
            return
        }
        setLocalNetworkDenied(false)
        if scanTask == nil {
            setDiscoveryScanning(false)
        }
        liveMdnsHosts = hosts
        let manualHosts = discoveredHosts.filter(\.manual)
        let byId = Dictionary(manualHosts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let mergedManual = byId.values.filter { manual in !hosts.contains { $0.id == manual.id } }
        setDiscoveredIfChanged(mergedManual + hosts)
    }

    private func finishScan(_ found: [MoonlightHost], finishSweep: Bool) {
        let merged = discoveredHosts.filter { old in !found.contains { $0.id == old.id } } + found
        setDiscoveredIfChanged(merged)
        if finishSweep {
            setDiscoveryScanning(false)
        }
    }
}

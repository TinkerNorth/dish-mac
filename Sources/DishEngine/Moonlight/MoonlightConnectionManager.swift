// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// Non-observable facade composing the 5 Moonlight collaborators (`discovery`,
/// `prober`, `pairing`, `memory`, `sessions`) and publishing reactive state streams.
@MainActor
package final class MoonlightConnectionManager {

    typealias CustomProbeOutcome = MoonlightCustomProbeOutcome

    package let events = PassthroughSubject<MoonlightConnectionEvent, Never>()
    let publishers = MoonlightManagerPublishers()
    let store: MoonlightHostStore
    let gateway: MoonlightHostGateway
    private(set) var identity: MoonlightPairingIdentity?
    lazy var uniqueId: String = store.uniqueId()

    let discovery: MoonlightDiscoveryCoordinator
    let prober: MoonlightHostProber
    let pairing: MoonlightPairingCoordinator
    let memory: MoonlightBindingMemory
    let sessions: MoonlightSessionOrchestrator

    private var epochs: [String: Int] = [:]

    init(
        store: MoonlightHostStore,
        gateway: MoonlightHostGateway,
        identity: MoonlightPairingIdentity?,
        edges: MoonlightSessionEdges,
        discover: (() async -> [MoonlightHost])? = nil,
        discoverOutcome: (() async -> BonjourScan.Outcome<MoonlightHost>)? = nil,
        startContinuousBrowse: ((@escaping @Sendable ([MoonlightHost], Bool) -> Void) -> DiscoveryBrowseHandle)? = nil,
        probeIntervalNs: UInt64 = WifiConnectionManager.DiscoveryPaths.defaultProbeIntervalNs,
        random: @escaping (Int) -> Data = { count in Data((0 ..< count).map { _ in UInt8.random(in: .min ... .max) }) },
        nonce: @escaping () -> String = { UUID().uuidString }
    ) {
        self.store = store
        self.gateway = gateway
        self.identity = identity
        let resolvedDiscover: () async -> BonjourScan.Outcome<MoonlightHost> = if let discoverOutcome {
            discoverOutcome
        } else if let discover {
            {
                let hosts = await discover()
                return BonjourScan.Outcome(found: hosts, localNetworkDenied: false)
            }
        } else {
            { BonjourScan.Outcome(found: [], localNetworkDenied: false) }
        }
        discovery = MoonlightDiscoveryCoordinator(
            discoverOutcome: resolvedDiscover,
            startContinuousBrowse: startContinuousBrowse,
            probeIntervalNs: probeIntervalNs
        )
        prober = MoonlightHostProber(store: store, gateway: gateway, nonce: nonce)
        pairing = MoonlightPairingCoordinator(store: store, gateway: gateway, random: random, nonce: nonce)
        memory = MoonlightBindingMemory(store: store)
        sessions = MoonlightSessionOrchestrator(store: store, gateway: gateway, edges: edges, random: random, nonce: nonce)
        discovery.manager = self
        prober.manager = self
        pairing.manager = self
        memory.manager = self
        sessions.manager = self
        publishers.rememberedHosts.send(store.hosts())
    }

    // MARK: - Published state projections

    var connections: [String: MoonlightConnection] {
        get { publishers.connections.value }
        set { publishers.connections.send(newValue) }
    }

    package var discoveredHosts: [MoonlightHost] {
        get { publishers.discoveredHosts.value }
        set { publishers.discoveredHosts.send(newValue) }
    }

    package var isScanning: Bool {
        publishers.isScanning.value
    }

    package var isDiscoveryActive: Bool {
        publishers.isDiscoveryActive.value
    }

    package var localNetworkDenied: Bool {
        publishers.localNetworkDenied.value
    }

    package var verifiedHostIds: Set<String> {
        get { publishers.verifiedHostIds.value }
        set { publishers.verifiedHostIds.send(newValue) }
    }

    package var sessionHostIds: Set<String> {
        get { publishers.sessionHostIds.value }
        set { publishers.sessionHostIds.send(newValue) }
    }

    package var pairingInFlight: Set<String> {
        get { publishers.pairingInFlight.value }
        set { publishers.pairingInFlight.send(newValue) }
    }

    var rememberedHosts: [RememberedMoonlightHost] {
        get { publishers.rememberedHosts.value }
        set { publishers.rememberedHosts.send(newValue) }
    }

    var hostFacts: [String: MoonlightServerInfo] {
        get { publishers.hostFacts.value }
        set { publishers.hostFacts.send(newValue) }
    }

    package var hostApps: [String: [MoonlightApp]] {
        get { publishers.hostApps.value }
        set { publishers.hostApps.send(newValue) }
    }

    var connectionsPublisher: AnyPublisher<[String: MoonlightConnection], Never> {
        publishers.connections.eraseToAnyPublisher()
    }

    var discoveredHostsPublisher: AnyPublisher<[MoonlightHost], Never> {
        publishers.discoveredHosts.eraseToAnyPublisher()
    }

    var isScanningPublisher: AnyPublisher<Bool, Never> {
        publishers.isScanning.eraseToAnyPublisher()
    }

    var isDiscoveryActivePublisher: AnyPublisher<Bool, Never> {
        publishers.isDiscoveryActive.eraseToAnyPublisher()
    }

    var localNetworkDeniedPublisher: AnyPublisher<Bool, Never> {
        publishers.localNetworkDenied.eraseToAnyPublisher()
    }

    var verifiedHostIdsPublisher: AnyPublisher<Set<String>, Never> {
        publishers.verifiedHostIds.eraseToAnyPublisher()
    }

    var sessionHostIdsPublisher: AnyPublisher<Set<String>, Never> {
        publishers.sessionHostIds.eraseToAnyPublisher()
    }

    var pairingInFlightPublisher: AnyPublisher<Set<String>, Never> {
        publishers.pairingInFlight.eraseToAnyPublisher()
    }

    var rememberedHostsPublisher: AnyPublisher<[RememberedMoonlightHost], Never> {
        publishers.rememberedHosts.eraseToAnyPublisher()
    }

    var hostFactsPublisher: AnyPublisher<[String: MoonlightServerInfo], Never> {
        publishers.hostFacts.eraseToAnyPublisher()
    }

    var hostAppsPublisher: AnyPublisher<[String: [MoonlightApp]], Never> {
        publishers.hostApps.eraseToAnyPublisher()
    }

    // MARK: - Pool & epoch coordination

    func get(_ id: String) -> MoonlightConnection? {
        connections[id]
    }

    package func phase(of hostId: String) -> MoonlightSessionPhase? {
        connections[hostId]?.phase
    }

    func adoptIdentity(_ identity: MoonlightPairingIdentity) {
        self.identity = identity
    }

    func findOrCreate(_ host: MoonlightHost) -> MoonlightConnection {
        if let existing = connections[host.id] {
            return existing
        }

        let fresh = MoonlightConnection(id: host.id, host: host)
        fresh.setEffectsRunner { [weak self, weak fresh] effects in
            guard let self, let fresh else { return }
            Task { @MainActor in await self.sessions.run(effects, on: fresh) }
        }
        connections[host.id] = fresh
        return fresh
    }

    func hostFor(_ hostId: String) -> MoonlightHost? {
        connections[hostId]?.host ?? store.host(id: hostId)?.host ?? discoveredHosts.first { $0.id == hostId }
    }

    func publishSessionHosts() {
        sessionHostIds = Set(connections.values.filter { $0.padCount > 0 && $0.phase != .idle }.map(\.id))
    }

    func epochOf(_ hostId: String) -> Int {
        epochs[hostId] ?? 0
    }

    func bumpEpoch(for hostId: String) {
        epochs[hostId, default: 0] += 1
    }

    func forgottenSince(_ hostId: String, _ epoch: Int) -> Bool {
        epochOf(hostId) != epoch
    }

    func setDiscoveryScanning(_ scanning: Bool) {
        if publishers.isScanning.value != scanning {
            publishers.isScanning.send(scanning)
        }
    }

    func setDiscoveryActiveState(_ active: Bool) {
        if publishers.isDiscoveryActive.value != active {
            publishers.isDiscoveryActive.send(active)
        }
    }

    func setLocalNetworkDenied(_ denied: Bool) {
        if publishers.localNetworkDenied.value != denied {
            publishers.localNetworkDenied.send(denied)
        }
    }

    func setDiscoveredIfChanged(_ list: [MoonlightHost]) {
        let sorted = list.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if discoveredHosts != sorted {
            discoveredHosts = sorted
        }
    }

    func mergeDiscovered(_ host: MoonlightHost) {
        setDiscoveredIfChanged(
            discoveredHosts.filter { !ManualAddressDeduplication.sameMoonlightHost($0, host) } + [host]
        )
    }

    func markVerified(_ hostId: String) {
        if !verifiedHostIds.contains(hostId) {
            verifiedHostIds.insert(hostId)
        }
    }

    func noteFacts(_ hostId: String, _ info: MoonlightServerInfo) {
        if hostFacts[hostId] != info {
            hostFacts[hostId] = info
        }
    }

    func clearForgottenHostState(_ id: String) {
        hostFacts.removeValue(forKey: id)
        hostApps.removeValue(forKey: id)
        connections.removeValue(forKey: id)
        discoveredHosts.removeAll { $0.id == id }
        verifiedHostIds.remove(id)
    }
}

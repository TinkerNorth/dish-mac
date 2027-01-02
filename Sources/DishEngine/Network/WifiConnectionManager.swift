// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation
import os

/// Non-observable facade composing the 5 Satellite collaborators (`discoveryCoordinator`,
/// `pairingCoordinator`, `sessionCoordinator`, `reconnectScheduler`, `customProbeService`,
/// `authAndDiag`) and owning the live connection pool.
@MainActor
package final class WifiConnectionManager {

    typealias ApprovalPolling = SatelliteApprovalPolling
    typealias DiscoveryPaths = SatelliteDiscoveryPaths
    typealias ScanTrigger = SatelliteScanTrigger
    typealias ScanResult = SatelliteScanResult
    typealias RetryState = SatelliteRetryState
    typealias CustomProbeOutcome = SatelliteCustomProbeOutcome
    typealias SessionGrant = SatelliteSessionGrant
    typealias OpenOutcome = SatelliteOpenOutcome
    typealias OfferStep = SatelliteOfferStep
    typealias OpenedSession = SatelliteOpenedSession
    typealias SessionClose = SatelliteSessionClose
    typealias SatelliteEndpoint = DishEngine.SatelliteEndpoint

    nonisolated static let discoveryLog = Logger(subsystem: "com.tinkernorth.dish", category: "discovery")

    let publishers = SatelliteManagerPublishers()
    let retryChanged = PassthroughSubject<Void, Never>()
    let events = PassthroughSubject<ConnectionEvent, Never>()
    let slotRegistrationFailed = PassthroughSubject<String, Never>()
    let store: ConnectionStore
    let pinMismatches = PinMismatchLog()
    lazy var deviceId = store.getOrCreateDeviceId()
    var deviceName = HostMachine.computerName()
    lazy var pairing = PairingClient(pinVerifier: makePinVerifier())
    lazy var http = HTTPClient(pinVerifier: makePinVerifier())

    let discoveryCoordinator: SatelliteDiscoveryCoordinator
    let pairingCoordinator: SatellitePairingCoordinator
    let sessionCoordinator = SatelliteSessionCoordinator()
    let reconnectScheduler: SatelliteReconnectScheduler
    let customProbeService = SatelliteCustomProbeService()
    let authAndDiag = SatelliteAuthAndDiagnostics()

    private var perConnCancellables: [String: Set<AnyCancellable>] = [:]

    init(
        store: ConnectionStore,
        approvalPolling: ApprovalPolling = .standard,
        discovery: DiscoveryPaths = .none,
        clock: any ClockPort = SystemClock()
    ) {
        self.store = store
        discoveryCoordinator = SatelliteDiscoveryCoordinator(paths: discovery)
        pairingCoordinator = SatellitePairingCoordinator(approvalPolling: approvalPolling)
        reconnectScheduler = SatelliteReconnectScheduler(clock: clock)
        discoveryCoordinator.manager = self
        pairingCoordinator.manager = self
        sessionCoordinator.manager = self
        reconnectScheduler.manager = self
        customProbeService.manager = self
        authAndDiag.manager = self
    }

    // MARK: - Published state projections

    package var connections: [String: WifiConnection] {
        publishers.connections.value
    }

    package var discoveredServers: [DiscoveredServer] {
        publishers.discoveredServers.value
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

    package var pairingInFlight: Set<String> {
        publishers.pairingInFlight.value
    }

    package var anyControllerRegistering: Bool {
        publishers.anyControllerRegistering.value
    }

    package var pairingGaps: [String: PairingGap] {
        store.withRefusals(publishers.pairingGaps.value)
    }

    var connectionsPublisher: AnyPublisher<[String: WifiConnection], Never> {
        publishers.connections.eraseToAnyPublisher()
    }

    var discoveredServersPublisher: AnyPublisher<[DiscoveredServer], Never> {
        publishers.discoveredServers.eraseToAnyPublisher()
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

    var pairingInFlightPublisher: AnyPublisher<Set<String>, Never> {
        publishers.pairingInFlight.eraseToAnyPublisher()
    }

    var anyControllerRegisteringPublisher: AnyPublisher<Bool, Never> {
        publishers.anyControllerRegistering.eraseToAnyPublisher()
    }

    var pairingGapsPublisher: AnyPublisher<[String: PairingGap], Never> {
        publishers.pairingGaps.map(store.withRefusals).eraseToAnyPublisher()
    }

    // MARK: - Trust, Pool & Lifecycle

    func makePinVerifier() -> PinVerifier {
        let pins = store.pinVault
        let mismatches = pinMismatches
        return { host, der in
            let presented = sha256FingerprintHex(der)
            switch tofuVerdict(pinned: pins.certPin(host: host), presented: presented) {
            case .trustFirstUse:
                pins.setCertPin(host: host, fingerprintHex: presented)
                return true
            case .match:
                return true
            case .mismatch:
                mismatches.record(host)
                return false
            }
        }
    }

    func get(_ id: String) -> WifiConnection? {
        connections[id]
    }

    func register(_ conn: WifiConnection) {
        var map = publishers.connections.value
        map[conn.id] = conn
        publishers.connections.send(map)
        var bag = Set<AnyCancellable>()
        conn.slotRegistrationFailed.sink { [weak self] slot in self?.slotRegistrationFailed.send(slot) }.store(in: &bag)
        conn.isRegisteringPublisher.sink { [weak self] _ in self?.recomputeAnyRegistering() }.store(in: &bag)
        conn.onTopologyChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.sessionCoordinator.syncSlots(conn) }
        }
        conn.session.callbacks.onRekeyNeeded = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.sessionCoordinator.rekeySession(conn) }
        }
        perConnCancellables[conn.id] = bag
    }

    func pooledConnection(for server: DiscoveredServer) -> WifiConnection {
        let id = WifiConnection.idFor(server)
        if let existing = connections[id] {
            return existing
        }

        let fresh = WifiConnection(id: id, server: server)
        register(fresh)
        return fresh
    }

    func connect(to server: DiscoveredServer, intent: ConnectIntent = .userInitiated) {
        let id = WifiConnection.idFor(server)
        if intent == .userInitiated {
            reconnectScheduler.userDisconnectedIds.remove(id)
            reconnectScheduler.clearRetry(id)
        }
        if let existing = connections[id], existing.hasSession {
            existing.updateServer(server)
            return
        }

        let conn = pooledConnection(for: server)
        conn.updateServer(server)
        conn.markConnecting()
        Task { await pairingCoordinator.pairAndConnect(conn: conn, server: server, intent: intent) }
    }

    func disconnect(id: String) {
        reconnectScheduler.userDisconnectedIds.insert(id)
        guard let close = closeLocally(id) else { return }
        Task { await closeRemotely(close) }
    }

    func closeForSleep(id: String) {
        guard let close = closeLocally(id) else { return }
        Task { await closeRemotely(close) }
    }

    func closeLocally(_ id: String) -> SessionClose? {
        guard let conn = connections[id] else { return nil }
        pairingCoordinator.dropPairing(id)
        let close = conn.connectionId.map { SessionClose(id: id, server: conn.server, connectionId: $0) }
        conn.markDisconnected()
        reconnectScheduler.clearRetry(id)
        return close
    }

    func sendClose(_ close: SessionClose, proof: String) {
        let did = deviceId
        let http = http
        Task.detached(priority: .utility) {
            await http.deleteSession(
                ip: close.server.ip,
                port: close.server.httpPort,
                connectionId: close.connectionId,
                deviceId: did,
                hmacProof: proof
            )
        }
    }

    func forget(id: String, stopScreenDelta: ScreenWriteDelta? = nil) {
        let endpoint = rememberedEndpoint(id)
        pairingCoordinator.dropPairing(id)
        let close = closeLocally(id)
        store.forget(id)
        store.forgetScreenGrant(for: id)
        var map = publishers.connections.value
        map.removeValue(forKey: id)
        publishers.connections.send(map)
        perConnCancellables.removeValue(forKey: id)
        sessionCoordinator.clearConnection(id, dropOverrides: true)
        clearPairingGap(id)
        reconnectScheduler.clearRetry(id)
        reconnectScheduler.userDisconnectedIds.remove(id)
        recomputeAnyRegistering()
        Task { await reconnectScheduler.signOff(id, endpoint: endpoint, close: close, stopScreenDelta: stopScreenDelta) }
    }

    func removePooled(id: String) {
        var map = publishers.connections.value
        map.removeValue(forKey: id)
        publishers.connections.send(map)
        perConnCancellables.removeValue(forKey: id)
        sessionCoordinator.clearConnection(id, dropOverrides: false)
        recomputeAnyRegistering()
    }

    private func closeRemotely(_ close: SessionClose) async {
        let proof = await authAndDiag.proofFor(close.id)
        sendClose(close, proof: proof)
    }

    private func recomputeAnyRegistering() {
        let any = connections.values.contains { $0.isRegisteringController }
        if publishers.anyControllerRegistering.value != any {
            publishers.anyControllerRegistering.send(any)
        }
    }

    private func rememberedEndpoint(_ id: String) -> SatelliteEndpoint? {
        if let pooled = connections[id] {
            return SatelliteEndpoint(ip: pooled.server.ip, httpPort: pooled.server.httpPort)
        }
        return store.remembered().first { $0.id == id }.map { SatelliteEndpoint(ip: $0.ip, httpPort: $0.httpPort) }
    }
}

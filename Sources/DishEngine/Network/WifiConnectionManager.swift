// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import CryptoKit
import DishCore
import Foundation
import Observation
import os

/// What the manager tells the app: a satellite that wants a PIN, or a failure
/// the user may need to hear about.
package enum ConnectionEvent: Equatable {
    case pairingRequired(DiscoveredServer)
    case failure(ConnectionFailure)
    /// A pairing attempt's failure, which the pairing card for that satellite
    /// shows itself.
    case pairingFailed(serverId: String, failure: ConnectionFailure)
}

/// Hosts whose presented TLS certificate mismatched the stored TOFU pin. The
/// pin verifier records on URLSession's delegate queue; the manager consumes
/// on the main actor, so a mismatch surfaces as an identity problem rather
/// than as "unreachable".
final class PinMismatchLog: Sendable {
    private let box = LockedBox<Set<String>>([], name: "wifi.pinMismatch")

    func record(_ host: String) {
        box.mutate { _ = $0.insert(host) }
    }

    /// True, and clears the breadcrumb, when `host` mismatched since the last
    /// consume.
    func consume(_ host: String) -> Bool {
        box.mutate { $0.remove(host) != nil }
    }
}

/// Who asked for a connect. Only a user-initiated attempt may surface a
/// failure; the automatic ones report through the row's state alone.
enum ConnectIntent {
    case userInitiated
    case autoReconnect
    case retryAfterDeath
}

/// Owns the pool of live and remembered satellite sessions. Each session runs
/// its own socket, heartbeat and alive tick, so several satellites stream in
/// parallel. The pairing, session, discovery and lifecycle flows live in the
/// extensions of the same name.
@MainActor
@Observable
package final class WifiConnectionManager {

    package private(set) var connections: [String: WifiConnection] = [:] {
        didSet { connectionsSubject.send(connections) }
    }

    package private(set) var discoveredServers: [DiscoveredServer] = [] {
        didSet { discoveredServersSubject.send(discoveredServers) }
    }

    package private(set) var isScanning = false {
        didSet { isScanningSubject.send(isScanning) }
    }

    package private(set) var isDiscoveryActive = false {
        didSet { isDiscoveryActiveSubject.send(isDiscoveryActive) }
    }

    /// Whether macOS refused this app the local network during the last scan.
    package private(set) var localNetworkDenied = false {
        didSet { localNetworkDeniedSubject.send(localNetworkDenied) }
    }

    /// Ids in the pair-and-handshake flow; the rows show a spinner.
    package private(set) var pairingInFlight: Set<String> = [] {
        didSet { pairingInFlightSubject.send(pairingInFlight) }
    }

    /// True while any pooled connection converges its slot over REST.
    package private(set) var anyControllerRegistering = false {
        didSet { anyControllerRegisteringSubject.send(anyControllerRegistering) }
    }

    /// Satellites that revoked this device's key, or never had one, and so
    /// read "Needs pairing" until a user-initiated pair succeeds.
    package private(set) var staleSatelliteIds: Set<String> = [] {
        didSet { staleSatelliteIdsSubject.send(staleSatelliteIds) }
    }

    @ObservationIgnored private let connectionsSubject = CurrentValueSubject<[String: WifiConnection], Never>([:])
    @ObservationIgnored private let discoveredServersSubject = CurrentValueSubject<[DiscoveredServer], Never>([])
    @ObservationIgnored private let isScanningSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored private let isDiscoveryActiveSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored private let localNetworkDeniedSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored private let pairingInFlightSubject = CurrentValueSubject<Set<String>, Never>([])
    @ObservationIgnored private let anyControllerRegisteringSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored private let staleSatelliteIdsSubject = CurrentValueSubject<Set<String>, Never>([])
    @ObservationIgnored let retryChanged = PassthroughSubject<Void, Never>()

    var connectionsPublisher: AnyPublisher<[String: WifiConnection], Never> {
        connectionsSubject.eraseToAnyPublisher()
    }

    var discoveredServersPublisher: AnyPublisher<[DiscoveredServer], Never> {
        discoveredServersSubject.eraseToAnyPublisher()
    }

    var isScanningPublisher: AnyPublisher<Bool, Never> {
        isScanningSubject.eraseToAnyPublisher()
    }

    var isDiscoveryActivePublisher: AnyPublisher<Bool, Never> {
        isDiscoveryActiveSubject.eraseToAnyPublisher()
    }

    var localNetworkDeniedPublisher: AnyPublisher<Bool, Never> {
        localNetworkDeniedSubject.eraseToAnyPublisher()
    }

    var pairingInFlightPublisher: AnyPublisher<Set<String>, Never> {
        pairingInFlightSubject.eraseToAnyPublisher()
    }

    var anyControllerRegisteringPublisher: AnyPublisher<Bool, Never> {
        anyControllerRegisteringSubject.eraseToAnyPublisher()
    }

    var staleSatelliteIdsPublisher: AnyPublisher<Set<String>, Never> {
        staleSatelliteIdsSubject.eraseToAnyPublisher()
    }

    @ObservationIgnored let events = PassthroughSubject<ConnectionEvent, Never>()
    /// The slot id the satellite refused to plug, so the hub rolls the
    /// binding back.
    @ObservationIgnored let slotRegistrationFailed = PassthroughSubject<String, Never>()

    nonisolated static let discoveryLog = Logger(subsystem: "com.tinkernorth.dish", category: "discovery")

    let store: ConnectionStore
    /// Path-B approval poll cadence; tests shrink it.
    let approvalPolling: ApprovalPolling
    /// The LAN's two discovery paths as one call; tests script a LAN.
    let discovery: DiscoveryPaths
    @ObservationIgnored lazy var deviceId = store.getOrCreateDeviceId()
    var deviceName = Host.current().localizedName ?? "This Mac"
    let pinMismatches = PinMismatchLog()
    @ObservationIgnored lazy var pairing = PairingClient(pinVerifier: makePinVerifier())
    @ObservationIgnored lazy var http = HTTPClient(pinVerifier: makePinVerifier())
    /// In-flight path-B approval polls by connection id, so a re-issued
    /// request supersedes the prior poll and forget or disconnect cancels it.
    var approvalPolls: [String: Task<Void, Never>] = [:]
    /// In-flight path-A PIN submissions by connection id, so an approval
    /// landing first can stop the one it beat.
    var pinSubmissions: [String: Task<Void, Never>] = [:]
    var activeScanTask: Task<Void, Never>?
    var continuousBroadcastTask: Task<Void, Never>?
    var continuousMdnsHandle: DiscoveryBrowseHandle?
    var continuousActive = false
    var liveBroadcastServers: [DiscoveredServer] = []
    var liveMdnsServers: [DiscoveredServer] = []
    var liveMdnsDenied = false
    var liveBroadcastDenied = false
    /// Each satellite's pairing as the card shows it.
    package let pairingAttempts = PairingAttempts()
    /// Per-connection reconnect throttle on the backoff curve.
    var retry: [String: RetryState] = [:]
    var retryTasks: [String: Task<Void, Never>] = [:]
    /// PCs the user explicitly disconnected during this run of Dish. Kept in
    /// memory only so automatic reconnect sweeps (wake, foreground, network
    /// recovery) leave them alone until the user asks to connect or Dish restarts.
    var userDisconnectedIds: Set<String> = []
    /// Per-satellite client catalog, fetched at session open.
    var catalogs: [String: CatalogDTO] = [:]
    /// Per-satellite capabilities probe, fetched at session open.
    var capabilities: [String: ServerCapabilitiesDTO] = [:]
    /// The user's per-binding Emulate pick, read as each descriptor is built.
    let typeOverrides = ControllerTypeStore()
    /// The satellite's motion word per binding, from the apply results.
    let motionStatus = MotionBackendStatusStore()
    /// The satellite's answer per binding, from the apply results.
    let applyAnswers = SlotApplyStore()

    private var perConnCancellables: [String: Set<AnyCancellable>] = [:]
    /// Depth-counted so a superseded approval flow unwinding after its
    /// cancellation cannot clear the marker its successor holds.
    private var pairingDepth: [String: Int] = [:]

    init(store: ConnectionStore, approvalPolling: ApprovalPolling = .standard, discovery: DiscoveryPaths = .live) {
        self.store = store
        self.approvalPolling = approvalPolling
        self.discovery = discovery
    }

    // MARK: - Pairing-in-flight marker

    func beginPairing(_ id: String) {
        pairingDepth[id, default: 0] += 1
        pairingInFlight.insert(id)
    }

    func endPairing(_ id: String) {
        let depth = (pairingDepth[id] ?? 1) - 1
        if depth > 0 {
            pairingDepth[id] = depth
        } else {
            pairingDepth.removeValue(forKey: id)
            pairingInFlight.remove(id)
        }
    }

    // MARK: - Trust

    /// First contact pins the certificate's SHA-256 fingerprint for the host;
    /// a later certificate that differs is refused and breadcrumbed. The
    /// store's pin accessors are lock-guarded because this runs on
    /// URLSession's delegate queue.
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

    func isRetryScheduled(for id: String) -> Bool {
        (retry[id]?.nextRetryAtMs ?? 0) > 0
    }

    // MARK: - Pool

    /// Insert `conn` into the pool and wire its signals: slot-apply failures
    /// roll the binding back, slot changes converge over REST, and a send
    /// counter near exhaustion re-keys the session.
    func register(_ conn: WifiConnection) {
        connections[conn.id] = conn
        var bag = Set<AnyCancellable>()
        conn.slotRegistrationFailed
            .sink { [weak self] slot in self?.slotRegistrationFailed.send(slot) }
            .store(in: &bag)
        conn.isRegisteringPublisher
            .sink { [weak self] _ in self?.recomputeAnyRegistering() }
            .store(in: &bag)
        conn.onTopologyChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.syncSlots(conn) }
        }
        conn.onRekeyNeeded = { [weak self, weak conn] in
            guard let self, let conn else { return }
            Task { await self.rekeySession(conn) }
        }
        perConnCancellables[conn.id] = bag
    }

    private func recomputeAnyRegistering() {
        anyControllerRegistering = connections.values.contains { $0.isRegisteringController }
    }

    /// The pool entry for `server`, created and registered on first use.
    func pooledConnection(for server: DiscoveredServer) -> WifiConnection {
        let id = WifiConnection.idFor(server)
        if let existing = connections[id] {
            return existing
        }
        let fresh = WifiConnection(id: id, server: server)
        register(fresh)
        return fresh
    }

    // MARK: - Scan state (written here; the discovery flow lives in its extension)

    /// True when a scan may start; a second request while one runs is dropped.
    func markScanStarted() -> Bool {
        if isScanning {
            return false
        }
        isScanning = true
        return true
    }

    func setDiscoveryActive(_ active: Bool) {
        guard isDiscoveryActive != active else { return }
        isDiscoveryActive = active
    }

    func setScanning(_ scanning: Bool) {
        guard isScanning != scanning else { return }
        isScanning = scanning
    }

    func publishScan(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool = false, finishSweep: Bool = true) {
        let sorted = servers.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if discoveredServers != sorted {
            discoveredServers = sorted
        }
        setLocalNetworkDenied(denied)
        if finishSweep, isScanning {
            isScanning = false
        }
    }

    func setLocalNetworkDenied(_ denied: Bool) {
        if localNetworkDenied != denied {
            localNetworkDenied = denied
        }
    }

    // MARK: - Stale markers

    func markStale(_ id: String) {
        if !staleSatelliteIds.contains(id) {
            staleSatelliteIds.insert(id)
        }
    }

    func clearStale(_ id: String) {
        if staleSatelliteIds.contains(id) {
            staleSatelliteIds.remove(id)
        }
    }

    // MARK: - Connect / disconnect / forget

    /// Idempotent: a second call while live or linking only refreshes the
    /// server record. A user action resets the backoff curve and lifts the
    /// replaced-session suppression.
    func connect(to server: DiscoveredServer, intent: ConnectIntent = .userInitiated) {
        let id = WifiConnection.idFor(server)
        if intent == .userInitiated {
            userDisconnectedIds.remove(id)
            clearRetry(id)
        }
        if let existing = connections[id], existing.hasSession {
            existing.updateServer(server)
            return
        }
        let conn = pooledConnection(for: server)
        conn.updateServer(server)
        conn.markConnecting()
        Task { await pairAndConnect(conn: conn, server: server, intent: intent) }
    }

    /// The user's switches reach every pooled connection, whose descriptor
    /// claims only what the switches allow.
    func applyForwardingFlags(_ flags: ForwardingFlags) {
        for conn in connections.values {
            conn.setForwardingFlags(flags)
        }
    }

    /// The switches in force for one satellite's bound controller.
    func applyForwardingFlags(_ flags: ForwardingFlags, to connectionId: String) {
        connections[connectionId]?.setForwardingFlags(flags)
    }

    /// A failure is surfaced only for an attempt the user made; automatic
    /// attempts report through the row's state.
    func emitFailureIfUserInitiated(_ intent: ConnectIntent, _ failure: ConnectionFailure) {
        if intent == .userInitiated {
            events.send(.failure(failure))
        }
    }

    /// Where a closed session's `DELETE /api/connections/{id}` goes.
    struct SessionClose {
        let id: String
        let server: DiscoveredServer
        let connectionId: String
    }

    /// Graceful close requested by the user: `DELETE /api/connections/{id}`.
    /// The row and the key survive, no scheduled retry resurrects the session,
    /// and automatic reconnect sweeps leave this PC alone until the user asks
    /// to connect again or Dish restarts.
    func disconnect(id: String) {
        userDisconnectedIds.insert(id)
        guard let close = closeLocally(id) else { return }
        Task { await closeRemotely(close) }
    }

    /// Graceful close for system sleep: closes the remote session without
    /// marking the PC user-disconnected so wake reopens it cleanly.
    func closeForSleep(id: String) {
        guard let close = closeLocally(id) else { return }
        Task { await closeRemotely(close) }
    }

    /// The row stops linking at once; nil when the satellite holds no
    /// session of ours to close.
    func closeLocally(_ id: String) -> SessionClose? {
        guard let conn = connections[id] else { return nil }
        dropPairing(id)
        let close = conn.connectionId.map { SessionClose(id: id, server: conn.server, connectionId: $0) }
        conn.markDisconnected()
        clearRetry(id)
        return close
    }

    private func closeRemotely(_ close: SessionClose) async {
        let proof = await proofFor(close.id)
        sendClose(close, proof: proof)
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

    /// Forget self-unpairs server-side (`DELETE /api/pair`) and closes the
    /// session before the key is dropped, because both proofs need the key;
    /// the row, the pin, the catalog and every retry marker go at once.
    func forget(id: String) {
        let endpoint = rememberedEndpoint(id)
        dropPairing(id)
        let close = closeLocally(id)
        store.forget(id)
        connections.removeValue(forKey: id)
        perConnCancellables.removeValue(forKey: id)
        catalogs.removeValue(forKey: id)
        capabilities.removeValue(forKey: id)
        typeOverrides.clearConnection(id)
        motionStatus.clearConnection(id)
        applyAnswers.clearConnection(id)
        clearStale(id)
        clearRetry(id)
        userDisconnectedIds.remove(id)
        recomputeAnyRegistering()
        Task { await signOff(id, endpoint: endpoint, close: close) }
    }

    /// Removes a pooled connection entry and its subscriptions without unpairing or forgetting keys.
    func removePooled(id: String) {
        connections.removeValue(forKey: id)
        perConnCancellables.removeValue(forKey: id)
        catalogs.removeValue(forKey: id)
        capabilities.removeValue(forKey: id)
        recomputeAnyRegistering()
    }

    /// Where a satellite's REST control plane answers.
    struct SatelliteEndpoint {
        let ip: String
        let httpPort: Int
    }
}

extension WifiConnectionManager {

    /// The key is read once for both proofs, and dropped once they are made.
    func signOff(_ id: String, endpoint: SatelliteEndpoint?, close: SessionClose?) async {
        let proof = await proofFor(id)
        selfUnpair(endpoint, proof: proof)
        if let close {
            sendClose(close, proof: proof)
        }
        store.forgetKey(for: id)
    }

    func selfUnpair(_ endpoint: SatelliteEndpoint?, proof: String) {
        guard let endpoint, !proof.isEmpty else { return }
        let did = deviceId
        let http = http
        Task.detached(priority: .utility) {
            await http.unpair(ip: endpoint.ip, port: endpoint.httpPort, deviceId: did, hmacProof: proof)
        }
    }

    func rememberedEndpoint(_ id: String) -> SatelliteEndpoint? {
        if let pooled = connections[id] {
            return SatelliteEndpoint(ip: pooled.server.ip, httpPort: pooled.server.httpPort)
        }
        return store.remembered().first { $0.id == id }.map { SatelliteEndpoint(ip: $0.ip, httpPort: $0.httpPort) }
    }
}

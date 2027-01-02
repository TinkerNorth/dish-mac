// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Forwarding facade methods on `WifiConnectionManager` delegating cleanly to
/// its 6 collaborators (`discoveryCoordinator`, `pairingCoordinator`,
/// `sessionCoordinator`, `reconnectScheduler`, `customProbeService`, `authAndDiag`).
extension WifiConnectionManager {

    // MARK: - State writers & flags

    var discovery: DiscoveryPaths {
        discoveryCoordinator.paths
    }

    var approvalPolling: ApprovalPolling {
        pairingCoordinator.approvalPolling
    }

    package var pairingAttempts: PairingAttempts {
        pairingCoordinator.pairingAttempts
    }

    var approvalPolls: [String: Task<Void, Never>] {
        pairingCoordinator.approvalPolls
    }

    var pinSubmissions: [String: Task<Void, Never>] {
        pairingCoordinator.pinSubmissions
    }

    var catalogs: [String: CatalogDTO] {
        sessionCoordinator.catalogs
    }

    var capabilities: [String: ServerCapabilitiesDTO] {
        sessionCoordinator.capabilities
    }

    var typeOverrides: ControllerTypeStore {
        sessionCoordinator.typeOverrides
    }

    var motionStatus: MotionBackendStatusStore {
        sessionCoordinator.motionStatus
    }

    var applyAnswers: SlotApplyStore {
        sessionCoordinator.applyAnswers
    }

    var retry: [String: RetryState] {
        get { reconnectScheduler.retry }
        set { reconnectScheduler.retry = newValue }
    }

    var retryTasks: [String: Task<Void, Never>] {
        reconnectScheduler.retryTasks
    }

    var userDisconnectedIds: Set<String> {
        get { reconnectScheduler.userDisconnectedIds }
        set { reconnectScheduler.userDisconnectedIds = newValue }
    }

    func markScanStarted() -> Bool {
        guard !publishers.isScanning.value else { return false }
        publishers.isScanning.send(true)
        return true
    }

    func setDiscoveryActive(_ active: Bool) {
        if publishers.isDiscoveryActive.value != active {
            publishers.isDiscoveryActive.send(active)
        }
    }

    func setScanning(_ scanning: Bool) {
        if publishers.isScanning.value != scanning {
            publishers.isScanning.send(scanning)
        }
    }

    func publishScan(_ servers: [DiscoveredServer], localNetworkDenied denied: Bool = false, finishSweep: Bool = true) {
        let sorted = servers.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if publishers.discoveredServers.value != sorted {
            let lost = Set(publishers.discoveredServers.value.map(\.id)).subtracting(sorted.map(\.id))
            for id in lost where pairingGaps[id] == .noKey(answered: true) {
                notePairingGap(.noKey(answered: false), for: id)
            }
            publishers.discoveredServers.send(sorted)
        }
        setLocalNetworkDenied(denied)
        if finishSweep, publishers.isScanning.value {
            publishers.isScanning.send(false)
        }
    }

    func setLocalNetworkDenied(_ denied: Bool) {
        if publishers.localNetworkDenied.value != denied {
            publishers.localNetworkDenied.send(denied)
        }
    }

    func insertPairingInFlight(_ id: String) {
        var set = publishers.pairingInFlight.value
        if set.insert(id).inserted {
            publishers.pairingInFlight.send(set)
        }
    }

    func removePairingInFlight(_ id: String) {
        var set = publishers.pairingInFlight.value
        if set.remove(id) != nil {
            publishers.pairingInFlight.send(set)
        }
    }

    /// A refusal stands until the PC is paired again: that this Mac then holds no key only follows from it.
    func notePairingGap(_ gap: PairingGap, for id: String) {
        let known = pairingGaps[id]
        guard known != gap, known != .refused else { return }
        var gaps = publishers.pairingGaps.value
        gaps[id] = gap == .refused ? nil : gap
        if gap == .refused {
            store.noteRefusal(of: id)
        }
        publishers.pairingGaps.send(gaps)
    }

    func clearPairingGap(_ id: String) {
        guard pairingGaps[id] != nil else { return }
        store.clearRefusal(of: id)
        var gaps = publishers.pairingGaps.value
        gaps.removeValue(forKey: id)
        publishers.pairingGaps.send(gaps)
    }

    /// An edited address was answered: a PC without a key is there to be paired, under the id it has now.
    func movePairingGap(from oldId: String, to id: String) {
        var gaps = publishers.pairingGaps.value
        guard gaps.removeValue(forKey: oldId) != nil else { return }
        gaps[id] = .noKey(answered: true)
        publishers.pairingGaps.send(gaps)
    }

    func emitFailureIfUserInitiated(_ intent: ConnectIntent, _ failure: ConnectionFailure) {
        if intent == .userInitiated {
            events.send(.failure(failure))
        }
    }

    func applyForwardingFlags(_ flags: ForwardingFlags) {
        for conn in connections.values {
            conn.setForwardingFlags(flags)
        }
    }

    func applyForwardingFlags(_ flags: ForwardingFlags, to connectionId: String) {
        connections[connectionId]?.setForwardingFlags(flags)
    }

    // MARK: - Discovery & Pairing

    func clearLocalNetworkDenied() {
        discoveryCoordinator.clearLocalNetworkDenied()
    }

    func startDiscovery(trigger: ScanTrigger = .user) {
        discoveryCoordinator.startDiscovery(trigger: trigger)
    }

    func startContinuousDiscovery() {
        discoveryCoordinator.startContinuousDiscovery()
    }

    func stopContinuousDiscovery(cancelExplicitScan: Bool = false) {
        discoveryCoordinator.stopContinuousDiscovery(cancelExplicitScan: cancelExplicitScan)
    }

    func pairWithClientPin(_ server: DiscoveredServer, clientPin: String) {
        pairingCoordinator.pairWithClientPin(server, clientPin: clientPin)
    }

    func pairWithPin(_ server: DiscoveredServer, pin: String) {
        pairingCoordinator.pairWithPin(server, pin: pin)
    }

    func cancelApproval(_ id: String) {
        pairingCoordinator.cancelApproval(id)
    }

    // MARK: - Sessions, Slots & Capabilities

    nonisolated static func classifyOpen(_ resp: SessionResponse) -> OpenOutcome {
        SatelliteSessionCoordinator.classifyOpen(resp)
    }

    nonisolated static func sessionMaterial(tokenHex: String, saltHex: String, pairingKey: Data) -> (token: UInt32, key: SymmetricKey)? {
        SatelliteSessionCoordinator.sessionMaterial(tokenHex: tokenHex, saltHex: saltHex, pairingKey: pairingKey)
    }

    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        SatelliteSessionCoordinator.versionFailure(for: verdict)
    }

    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        await sessionCoordinator.openSession(conn: conn, server: server, intent: intent)
    }

    func rekeySession(_ conn: WifiConnection) async {
        await sessionCoordinator.rekeySession(conn)
    }

    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> OfferStep {
        sessionCoordinator.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        sessionCoordinator.cacheCatalog(catalog, for: id)
    }

    func defaultControllerType(for id: String, family: PadFamily = .other) -> Int {
        sessionCoordinator.defaultControllerType(for: id, family: family)
    }

    func resolveControllerType(for id: String, slotId: String, family: PadFamily) -> Int {
        sessionCoordinator.resolveControllerType(for: id, slotId: slotId, family: family)
    }

    func cacheCapabilities(_ probe: ServerCapabilitiesDTO, for id: String, session: UUID) {
        sessionCoordinator.cacheCapabilities(probe, for: id, session: session)
    }

    func submittedSlots(on conn: WifiConnection) -> [SubmittedSlot] {
        sessionCoordinator.submittedSlots(on: conn)
    }

    func syncSlots(_ conn: WifiConnection) async {
        await sessionCoordinator.syncSlots(conn)
    }

    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        await sessionCoordinator.resendSlot(slotId, on: conn)
    }

    func recordSessionBackend(_ results: [ControllerApplyDto], sent: [SubmittedSlot], conn: WifiConnection) {
        sessionCoordinator.recordSessionBackend(results, sent: sent, conn: conn)
    }

    func recordRenewedSlots(_ results: [ControllerApplyDto], sent: [SubmittedSlot], conn: WifiConnection) {
        sessionCoordinator.recordRenewedSlots(results, sent: sent, conn: conn)
    }

    func recordSlotOutcome(_ applied: ControllerApplyDto?, index: Int, conn: WifiConnection) {
        sessionCoordinator.recordSlotOutcome(applied, index: index, conn: conn)
    }

    // MARK: - Reconnect, Custom Probe, Auth & Diagnostics

    static func nowMs() -> Int64 {
        SatelliteReconnectScheduler.nowMs()
    }

    func monotonicNowMs() -> Int64 {
        reconnectScheduler.nowMs()
    }

    func isRetryScheduled(for id: String) -> Bool {
        reconnectScheduler.isRetryScheduled(for: id)
    }

    func handleClose(_ id: String, reasonByte: UInt8) {
        reconnectScheduler.handleClose(id, reasonByte: reasonByte)
    }

    func runReconcile(_ conn: WifiConnection) async {
        await reconnectScheduler.runReconcile(conn)
    }

    func scheduleRetry(_ id: String) {
        reconnectScheduler.scheduleRetry(id)
    }

    func suppressRetry(_ id: String) {
        reconnectScheduler.suppressRetry(id)
    }

    func clearRetry(_ id: String) {
        reconnectScheduler.clearRetry(id)
    }

    func autoReconnectAll() {
        reconnectScheduler.autoReconnectAll()
    }

    func closeSessionsForSleep() {
        reconnectScheduler.closeSessionsForSleep()
    }

    func resumeAfterWake() {
        reconnectScheduler.resumeAfterWake()
    }

    package func remembered() -> [RememberedWifi] {
        store.remembered()
    }

    func pairingKeyData(for id: String) async -> Data? {
        await authAndDiag.pairingKeyData(for: id)
    }

    func proofFor(_ id: String) async -> String {
        await authAndDiag.proofFor(id)
    }

    func handleTerminalAuth(_ id: String, loud: Bool) {
        authAndDiag.handleTerminalAuth(id, loud: loud)
    }

    func connectionSnapshots(budget: TimeInterval = HostSnapshotPolicy.timeoutSeconds) async -> [String: HostSnapshotVerdict] {
        await authAndDiag.connectionSnapshots(budget: budget)
    }

    func capabilitiesFacts(_ id: String) -> SatelliteCapabilitiesFacts? {
        authAndDiag.capabilitiesFacts(id)
    }

    func sessionFacts(_ id: String, records: [String: String]) -> BundleSessionFacts? {
        authAndDiag.sessionFacts(id, records: records)
    }

    func probeReachability(host: String, controlPort: Int) async -> HostReachability {
        await customProbeService.probeReachability(host: host, controlPort: controlPort)
    }

    func isSatelliteReachable(host: String, controlPort: Int) async -> Bool {
        await customProbeService.isSatelliteReachable(host: host, controlPort: controlPort)
    }

    func probeAndConnectCustom(host: String, controlPort: Int, udpPort: Int, isIpv6: Bool) async -> CustomProbeOutcome {
        await customProbeService.probeAndConnectCustom(host: host, controlPort: controlPort, udpPort: udpPort, isIpv6: isIpv6)
    }

    func makeReadOnlyProbeVerifier(
        expectedPin: String?,
        presentedPin: TrackedLock<String?>,
        mismatched: TrackedLock<Bool>
    ) -> PinVerifier {
        customProbeService.makeReadOnlyProbeVerifier(
            expectedPin: expectedPin,
            presentedPin: presentedPin,
            mismatched: mismatched
        )
    }

    func editRememberedAddress(
        connectionId: String,
        host: String,
        controlPort: Int,
        udpPort: Int,
        isIpv6: Bool
    ) async -> (outcome: CustomProbeOutcome, migratedId: String?) {
        await customProbeService.editRememberedAddress(
            connectionId: connectionId, host: host, controlPort: controlPort, udpPort: udpPort, isIpv6: isIpv6
        )
    }
}

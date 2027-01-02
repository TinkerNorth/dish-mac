// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns Satellite Path-A (typed operator PIN) and Path-B (client PIN approval
/// polling) pairing workflows extracted from `WifiConnectionManager`.
@MainActor
final class SatellitePairingCoordinator {

    private static let submitAnsweredPending = true

    fileprivate enum PollStep {
        case keepPolling
        case finished
    }

    let approvalPolling: SatelliteApprovalPolling
    let pairingAttempts = PairingAttempts()
    var approvalPolls: [String: Task<Void, Never>] = [:]
    var pinSubmissions: [String: Task<Void, Never>] = [:]
    private var pairingDepth: [String: Int] = [:]

    weak var manager: WifiConnectionManager?

    init(approvalPolling: SatelliteApprovalPolling) {
        self.approvalPolling = approvalPolling
    }

    func beginPairing(_ id: String) {
        pairingDepth[id, default: 0] += 1
        manager?.insertPairingInFlight(id)
    }

    func endPairing(_ id: String) {
        let depth = (pairingDepth[id] ?? 1) - 1
        if depth > 0 {
            pairingDepth[id] = depth
        } else {
            pairingDepth.removeValue(forKey: id)
            manager?.removePairingInFlight(id)
        }
    }

    // MARK: - Connect-time pairing & Path A (operator PIN)

    func pairAndConnect(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        guard let manager else { return }
        let id = WifiConnection.idFor(server)
        let hasStoredKey = await manager.store.keyReader.pairingKeyHex(for: id)?.count == 64
        if hasStoredKey {
            await manager.sessionCoordinator.openSession(conn: conn, server: server, intent: intent)
            return
        }
        if intent != .userInitiated {
            conn.markDisconnected()
            await manager.authAndDiag.noteMissingKey(for: server)
            return
        }
        await probeAndOpen(conn: conn, server: server)
    }

    func pairWithPin(_ server: DiscoveredServer, pin: String) {
        guard let manager else { return }
        let conn = manager.pooledConnection(for: server)
        conn.markConnecting()
        cancelPinSubmission(conn.id)
        pairingAttempts.startSubmission(conn.id)
        pinSubmissions[conn.id] = Task { [weak self] in
            await self?.submitPin(conn: conn, server: server, pin: pin)
        }
    }

    func pairWithClientPin(_ server: DiscoveredServer, clientPin: String) {
        guard let manager else { return }
        let conn = manager.pooledConnection(for: server)
        conn.updateServer(server)
        conn.markConnecting()
        cancelApprovalPoll(conn.id)
        pairingAttempts.awaitApproval(conn.id, clientPin: clientPin)
        approvalPolls[conn.id] = Task { [weak self] in
            await self?.runApprovalFlow(conn: conn, server: server, clientPin: clientPin)
        }
    }

    func cancelApproval(_ id: String) {
        guard let attempt = pairingAttempts.state[id], attempt.phase != .approved else { return }
        dropPairing(id)
        if let conn = manager?.connections[id], !conn.hasLiveSession {
            conn.markDisconnected()
        }
    }

    func dropPairing(_ id: String) {
        cancelApprovalPoll(id)
        cancelPinSubmission(id)
        pairingAttempts.end(id)
    }

    func cancelApprovalPoll(_ id: String) {
        approvalPolls.removeValue(forKey: id)?.cancel()
    }

    func cancelPinSubmission(_ id: String) {
        pinSubmissions.removeValue(forKey: id)?.cancel()
    }

    func adoptPairedKey(_ sharedKey: String, conn: WifiConnection, server: DiscoveredServer) async {
        guard let manager else { return }
        manager.store.setSharedKey(sharedKey, for: conn.id)
        manager.clearPairingGap(conn.id)
        await manager.sessionCoordinator.openSession(conn: conn, server: server, intent: .userInitiated)
    }

    func reportPairingFailure(_ conn: WifiConnection, _ failure: ConnectionFailure) {
        if approvalPolls[conn.id] == nil, pinSubmissions[conn.id] == nil {
            conn.markDisconnected()
        }
        manager?.events.send(.pairingFailed(serverId: conn.id, failure: failure))
    }

    func unreachableFailure(_ server: DiscoveredServer, detail: String) -> ConnectionFailure {
        if manager?.pinMismatches.consume(server.ip) == true {
            return .identityChanged
        }
        return .unreachable(detail: detail)
    }

    // MARK: - Path-A & probe flows

    private func probeAndOpen(conn: WifiConnection, server: DiscoveredServer) async {
        guard let manager else { return }
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let pair = await manager.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: "",
            protocolVersion: offered
        )
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            conn.setIdentityChanged(false)
            await adoptPairedKey(sharedKey, conn: conn, server: server)
        case .authRequired, .pendingApproval, .pairingWindowClosed, .rateLimited, .pinBurned:
            conn.setIdentityChanged(false)
            conn.markDisconnected()
            manager.notePairingGap(.noKey(answered: true), for: conn.id)
            manager.events.send(.pairingRequired(server))
        case let .versionMismatch(supported, supportedMin):
            if manager.sessionCoordinator.lowerOfferOrFail(
                conn, intent: .userInitiated, offered: offered, supported: supported, supportedMin: supportedMin
            ) {
                await probeAndOpen(conn: conn, server: server)
            }
        case let .unreachable(detail):
            let failure = unreachableFailure(server, detail: detail)
            conn.setIdentityChanged(failure == .identityChanged)
            conn.markDisconnected()
            if failure != .identityChanged {
                manager.notePairingGap(.noKey(answered: false), for: conn.id)
            }
            manager.events.send(.failure(failure))
        }
    }

    private func submitPin(conn: WifiConnection, server: DiscoveredServer, pin: String) async {
        guard let manager else { return }
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let pair = await manager.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: pin,
            protocolVersion: offered
        )
        if Task.isCancelled {
            return
        }
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            pinSubmissions.removeValue(forKey: conn.id)
            cancelApprovalPoll(conn.id)
            pairingAttempts.end(conn.id)
            await adoptPairedKey(sharedKey, conn: conn, server: server)
        case .authRequired, .pairingWindowClosed:
            rejectPin(conn, .wrongPin, failure: .pairingRejected(detail: pair.error))
        case let .pinBurned(retryAfterSec), let .rateLimited(retryAfterSec):
            rejectPin(conn, .pinBurned(retryAfterSec: retryAfterSec), failure: .pairingRateLimited(retryAfterSec: retryAfterSec))
        case .pendingApproval:
            rejectPin(conn, .pending, failure: .pairingRejected(detail: pair.error))
        case let .versionMismatch(supported, supportedMin):
            await settlePinOffer(conn: conn, server: server, pin: pin, offered: offered, supported: supported, supportedMin: supportedMin)
        case let .unreachable(detail):
            let failure = unreachableFailure(server, detail: detail)
            rejectPin(conn, failure == .identityChanged ? .identityChanged : .unreachable, failure: failure)
        }
    }

    private func settlePinOffer(
        conn: WifiConnection,
        server: DiscoveredServer,
        pin: String,
        offered: Int,
        supported: Int,
        supportedMin: Int
    ) async {
        guard let manager else { return }
        switch manager.sessionCoordinator.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) {
        case .retryLower:
            await submitPin(conn: conn, server: server, pin: pin)
        case let .failed(failure):
            rejectPin(conn, .versionMismatch, failure: failure)
        }
    }

    private func rejectPin(_ conn: WifiConnection, _ rejection: PinRejection, failure: ConnectionFailure) {
        pinSubmissions.removeValue(forKey: conn.id)
        pairingAttempts.reject(conn.id, rejection)
        reportPairingFailure(conn, failure)
    }
}

private extension SatellitePairingCoordinator {

    // MARK: - Path-B approval polling

    func runApprovalFlow(conn: WifiConnection, server: DiscoveredServer, clientPin: String) async {
        guard let manager else { return }
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let submitted = await manager.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: "",
            clientPin: clientPin,
            protocolVersion: offered
        )
        if Task.isCancelled {
            return
        }
        guard await submissionNeedsPolling(submitted, conn: conn, server: server, clientPin: clientPin, offered: offered) else { return }
        await pollApproval(conn: conn, server: server)
    }

    func submissionNeedsPolling(
        _ submitted: PairResponse,
        conn: WifiConnection,
        server: DiscoveredServer,
        clientPin: String,
        offered: Int
    ) async -> Bool {
        switch PairingClient.classify(submitted) {
        case .pendingApproval:
            return true
        case let .success(sharedKey):
            await adoptApproval(sharedKey, conn: conn, server: server)
        case let .versionMismatch(supported, supportedMin):
            await settleApprovalOffer(
                conn: conn, server: server, clientPin: clientPin, offered: offered, supported: supported, supportedMin: supportedMin
            )
        case .pairingWindowClosed:
            endApproval(conn, phase: .pairingWindowClosed, failure: .pairingWindowClosed)
        case let .rateLimited(retryAfterSec), let .pinBurned(retryAfterSec):
            endApproval(
                conn, phase: .rateLimited(retryAfterSec: retryAfterSec), failure: .pairingRateLimited(retryAfterSec: retryAfterSec)
            )
        case .authRequired:
            endApproval(conn, phase: .timedOut, failure: .pairingRejected(detail: submitted.error))
        case let .unreachable(detail):
            let failure = unreachableFailure(server, detail: detail)
            endApproval(conn, phase: failure == .identityChanged ? .identityChanged : .timedOut, failure: failure)
        }
        return false
    }

    func settleApprovalOffer(
        conn: WifiConnection,
        server: DiscoveredServer,
        clientPin: String,
        offered: Int,
        supported: Int,
        supportedMin: Int
    ) async {
        guard let manager else { return }
        switch manager.sessionCoordinator.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) {
        case .retryLower:
            await runApprovalFlow(conn: conn, server: server, clientPin: clientPin)
        case let .failed(failure):
            endApproval(conn, phase: .versionMismatch, failure: failure)
        }
    }

    func pollApproval(conn: WifiConnection, server: DiscoveredServer) async {
        guard let manager else { return }
        let started = approvalPolling.clock.uptimeSeconds()
        while await waitOneInterval() {
            let status = await manager.pairing.pairStatus(ip: server.ip, port: server.httpPort, deviceId: manager.deviceId)
            if Task.isCancelled || conn.state == .live {
                return
            }
            let elapsedMs = Int((approvalPolling.clock.uptimeSeconds() - started) * 1000)
            if await applyApprovalReply(status, elapsedMs: elapsedMs, conn: conn, server: server) == .finished {
                return
            }
        }
    }

    func waitOneInterval() async -> Bool {
        try? await Task.sleep(nanoseconds: UInt64(approvalPolling.intervalMs) * 1_000_000)
        return !Task.isCancelled
    }

    func applyApprovalReply(
        _ status: PairStatusResponse,
        elapsedMs: Int,
        conn: WifiConnection,
        server: DiscoveredServer
    ) async -> PollStep {
        if !status.reachable, manager?.pinMismatches.consume(server.ip) == true {
            endApproval(conn, phase: .identityChanged, failure: .identityChanged)
            return .finished
        }
        if let terminal = terminalStatusTermination(status) {
            endApproval(conn, phase: terminal.phase, failure: terminal.failure)
            return .finished
        }
        let reply = PairingClient.approvalReply(status)
        let verdict = classifyApproval(reply, sawPending: Self.submitAnsweredPending)
        let action = nextReversePairingAction(verdict: verdict, elapsedMs: elapsedMs, deadlineMs: approvalPolling.timeoutMs)
        switch action {
        case let .approve(sharedKeyHex):
            await adoptApproval(sharedKeyHex, conn: conn, server: server)
            return .finished
        case .decline:
            endApproval(conn, phase: .declined, failure: .approvalDeclined)
            return .finished
        case .timeOut:
            endApproval(conn, phase: .timedOut, failure: .approvalTimedOut)
            return .finished
        case .keepPolling:
            return .keepPolling
        }
    }

    func terminalStatusTermination(
        _ status: PairStatusResponse
    ) -> (phase: ReversePairingPhase, failure: ConnectionFailure)? {
        if status.httpStatus == 403 || status.error == ProtocolConstants.pairingWindowClosedError {
            return (.pairingWindowClosed, .pairingWindowClosed)
        }
        if status.httpStatus == 429
            || status.error == ProtocolConstants.rateLimitedError
            || status.error == ProtocolConstants.pinBurnedError
        {
            let wait = max(0, status.retryAfterSec ?? 0)
            return (.rateLimited(retryAfterSec: wait), .pairingRateLimited(retryAfterSec: wait))
        }
        return nil
    }

    func adoptApproval(_ sharedKey: String, conn: WifiConnection, server: DiscoveredServer) async {
        approvalPolls.removeValue(forKey: conn.id)
        cancelPinSubmission(conn.id)
        pairingAttempts.finish(conn.id, phase: .approved)
        await adoptPairedKey(sharedKey, conn: conn, server: server)
        pairingAttempts.end(conn.id)
    }

    func endApproval(_ conn: WifiConnection, phase: ReversePairingPhase, failure: ConnectionFailure) {
        approvalPolls.removeValue(forKey: conn.id)
        pairingAttempts.finish(conn.id, phase: phase)
        reportPairingFailure(conn, failure)
    }
}

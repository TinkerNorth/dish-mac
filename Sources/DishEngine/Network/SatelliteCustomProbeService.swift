// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Owns Satellite custom-address DNS resolution, parallel reachability probing,
/// read-only TOFU verification, and safe address editing extracted from `WifiConnectionManager`.
@MainActor
final class SatelliteCustomProbeService {

    weak var manager: WifiConnectionManager?
    /// The IPv4 address behind a name. It blocks for as long as the network takes to answer.
    private let lookup: @Sendable (String) -> String?

    init(lookup: @escaping @Sendable (String) -> String? = resolveIpv4Hostname) {
        self.lookup = lookup
    }

    func probeReachability(host: String, controlPort: Int) async -> HostReachability {
        guard let manager, let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: false) else {
            return .unreachable
        }
        if await manager.http.probeHostReachable(ip: resolvedIp, port: controlPort) {
            return .reachable
        }
        if manager.pinMismatches.consume(resolvedIp) {
            return .identityChanged
        }
        return .unreachable
    }

    func isSatelliteReachable(host: String, controlPort: Int) async -> Bool {
        await probeReachability(host: host, controlPort: controlPort) == .reachable
    }

    func probeAndConnectCustom(
        host: String,
        controlPort: Int,
        udpPort: Int,
        isIpv6: Bool
    ) async -> SatelliteCustomProbeOutcome {
        guard let manager else { return .cancelled }
        if isIpv6 {
            return .ipv6Unsupported
        }
        guard let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: isIpv6) else {
            return Task.isCancelled ? .cancelled : .unreachable(detail: "Could not resolve \(host)")
        }
        guard !Task.isCancelled else { return .cancelled }
        let candidate = ManualAddressDeduplication.resolveSatelliteCandidate(
            host: host,
            resolvedIp: resolvedIp,
            controlPort: controlPort,
            udpPort: udpPort,
            remembered: manager.store.remembered(),
            discovered: manager.discoveredServers,
            pooled: manager.connections.values.map(\.server)
        )
        let existing = manager.store.remembered().first { $0.id == candidate.id }
            ?? manager.store.remembered().first { $0.ip == resolvedIp && $0.udpPort == udpPort }
        if let existing {
            let keyCount = await manager.store.keyReader.pairingKeyHex(for: existing.id)?.count ?? 0
            guard !Task.isCancelled else { return .cancelled }
            if keyCount == 64 {
                return await probeKnownSatellite(candidate: candidate)
            }
        }
        let conn = manager.pooledConnection(for: candidate)
        conn.updateServer(candidate)
        return await attemptCustomProbe(conn: conn, candidate: candidate)
    }

    func makeReadOnlyProbeVerifier(
        expectedPin: String?,
        presentedPin: TrackedLock<String?>,
        mismatched: TrackedLock<Bool>
    ) -> PinVerifier {
        let pins = manager?.store.pinVault
        return { host, der in
            let presented = sha256FingerprintHex(der)
            let baseline = expectedPin ?? pins?.certPin(host: host)
            switch tofuVerdict(pinned: baseline, presented: presented) {
            case .trustFirstUse, .match:
                presentedPin.withLock { $0 = presented }
                return true
            case .mismatch:
                mismatched.withLock { $0 = true }
                return false
            }
        }
    }

    func editRememberedAddress(
        connectionId: String,
        host: String,
        controlPort: Int,
        udpPort: Int,
        isIpv6: Bool
    ) async -> (outcome: SatelliteCustomProbeOutcome, migratedId: String?) {
        guard manager != nil else { return (.cancelled, nil) }
        if isIpv6 {
            return (.ipv6Unsupported, nil)
        }
        guard let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: isIpv6) else {
            return (Task.isCancelled ? .cancelled : .unreachable(detail: "Could not resolve \(host)"), nil)
        }
        guard !Task.isCancelled else { return (.cancelled, nil) }
        let (oldServer, candidate) = buildEditCandidate(
            connectionId: connectionId,
            host: host,
            resolvedIp: resolvedIp,
            controlPort: controlPort,
            udpPort: udpPort
        )
        return await probeAndCommitEdit(connectionId: connectionId, oldServer: oldServer, candidate: candidate)
    }

    private func buildEditCandidate(
        connectionId: String,
        host: String,
        resolvedIp: String,
        controlPort: Int,
        udpPort: Int
    ) -> (oldServer: DiscoveredServer?, candidate: DiscoveredServer) {
        let existing = manager?.store.remembered().first { $0.id == connectionId }
        let existingServer = manager?.connections[connectionId]?.server
        let oldServer = existingServer ?? existing?.toDiscovered()
        let candidate = DiscoveredServer(
            name: existing?.name ?? existingServer?.name ?? host,
            ip: resolvedIp,
            udpPort: udpPort,
            pairPort: controlPort,
            httpPort: controlPort,
            machineId: existing?.machineId ?? existingServer?.machineId ?? "",
            source: .manual
        )
        return (oldServer, candidate)
    }

    private func probeAndCommitEdit(
        connectionId: String,
        oldServer: DiscoveredServer?,
        candidate: DiscoveredServer
    ) async -> (outcome: SatelliteCustomProbeOutcome, migratedId: String?) {
        guard let manager else { return (.cancelled, nil) }
        let expectedPin = oldServer.flatMap { manager.store.certPin(host: $0.ip) }
        let probeResult = await probeSatelliteReadOnly(candidate: candidate, expectedPin: expectedPin)
        guard !Task.isCancelled else { return (.cancelled, nil) }
        if probeResult.mismatched {
            return (.unreachable(detail: "Security identity changed"), nil)
        }
        guard probeResult.probe.reachable else {
            return (.unreachable(detail: probeResult.probe.error ?? "Server unreachable"), nil)
        }
        let endpointChanged = satelliteEndpointChanged(oldServer: oldServer, candidate: candidate)
        let needsClose = manager.connections[connectionId]?.connectionId != nil && (candidate.id != connectionId || endpointChanged)
        let closeProof = needsClose ? await manager.authAndDiag.proofFor(connectionId) : nil
        guard !Task.isCancelled else { return (.cancelled, nil) }
        commitEditedSatellite(
            oldId: connectionId,
            candidate: candidate,
            presentedPin: probeResult.presentedPin,
            endpointChanged: endpointChanged,
            closeProof: closeProof
        )
        return (.connectedOrUpdated, candidate.id)
    }

    // MARK: - Helpers

    private func satelliteEndpointChanged(oldServer: DiscoveredServer?, candidate: DiscoveredServer) -> Bool {
        oldServer.map {
            $0.ip != candidate.ip || $0.pairPort != candidate.pairPort
                || $0.httpPort != candidate.httpPort || $0.udpPort != candidate.udpPort
        } ?? true
    }

    private func probeSatelliteReadOnly(
        candidate: DiscoveredServer,
        expectedPin: String?
    ) async -> (probe: PairResponse, presentedPin: String?, mismatched: Bool) {
        guard let manager else { return (PairResponse(reachable: false), nil, false) }
        let presentedPin = TrackedLock<String?>(nil, "wifi.editProbe.pin")
        let mismatched = TrackedLock(false, "wifi.editProbe.mismatch")
        let verifier = makeReadOnlyProbeVerifier(expectedPin: expectedPin, presentedPin: presentedPin, mismatched: mismatched)
        let probeClient = PairingClient(pinVerifier: verifier)
        let probe = await probeClient.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: "",
            protocolVersion: ProtocolConstants.protocolVersion
        )
        return (probe, presentedPin.withLock { $0 }, mismatched.withLock { $0 })
    }

    private func commitEditedSatellite(
        oldId: String,
        candidate: DiscoveredServer,
        presentedPin: String?,
        endpointChanged: Bool,
        closeProof: String?
    ) {
        guard let manager else { return }
        if candidate.id != oldId {
            let migratedSlots = manager.connections[oldId]?.slotTable.slots.sorted {
                $0.value.controllerIndex < $1.value.controllerIndex
            } ?? []
            if let close = manager.closeLocally(oldId), let closeProof {
                manager.sendClose(close, proof: closeProof)
            }
            manager.store.replaceLegacyRow(oldId: oldId, with: candidate)
            persistProbedPinIfAbsent(presentedPin, host: candidate.ip)
            manager.sessionCoordinator.typeOverrides.migrateConnection(from: oldId, to: candidate.id)
            manager.sessionCoordinator.motionStatus.migrateConnection(from: oldId, to: candidate.id)
            manager.sessionCoordinator.applyAnswers.migrateConnection(from: oldId, to: candidate.id)
            manager.movePairingGap(from: oldId, to: candidate.id)
            manager.reconnectScheduler.clearRetry(oldId)
            manager.removePooled(id: oldId)
            let newConn = manager.pooledConnection(for: candidate)
            for (slotId, slot) in migratedSlots {
                let resolved = manager.sessionCoordinator.resolveControllerType(for: candidate.id, slotId: slotId, family: slot.family)
                newConn.attachSlot(slotId, controllerType: resolved, capabilities: slot.capabilities, family: slot.family)
            }
            manager.connect(to: candidate, intent: .userInitiated)
            return
        }
        if endpointChanged, let close = manager.closeLocally(oldId), let closeProof {
            manager.sendClose(close, proof: closeProof)
        }
        manager.store.remember(candidate)
        persistProbedPinIfAbsent(presentedPin, host: candidate.ip)
        manager.movePairingGap(from: oldId, to: candidate.id)
        manager.connections[oldId]?.updateServer(candidate)
        manager.connect(to: candidate, intent: .userInitiated)
    }

    private func persistProbedPinIfAbsent(_ presentedPin: String?, host: String) {
        guard let manager, let presentedPin, manager.store.certPin(host: host) == nil else { return }
        manager.store.setCertPin(host: host, fingerprintHex: presentedPin)
    }

    private func probeKnownSatellite(candidate: DiscoveredServer) async -> SatelliteCustomProbeOutcome {
        guard let manager else { return .cancelled }
        let probe = await manager.pairing.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: "",
            protocolVersion: ProtocolConstants.protocolVersion
        )
        guard !Task.isCancelled else { return .cancelled }
        guard probe.reachable || probe.httpStatus > 0 else {
            return .unreachable(detail: probe.error ?? "Server unreachable")
        }
        manager.store.remember(candidate)
        manager.connect(to: candidate, intent: .userInitiated)
        return .connectedOrUpdated
    }

    private func attemptCustomProbe(conn: WifiConnection, candidate: DiscoveredServer) async -> SatelliteCustomProbeOutcome {
        guard let manager else { return .cancelled }
        let offered = conn.offeredProtocolVersion
        let pair = await manager.pairing.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            pin: "",
            protocolVersion: offered
        )
        guard !Task.isCancelled else { return .cancelled }
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            await manager.pairingCoordinator.adoptPairedKey(sharedKey, conn: conn, server: candidate)
            guard !Task.isCancelled else { return .cancelled }
            return .connectedOrUpdated
        case .authRequired, .pendingApproval, .pairingWindowClosed, .rateLimited, .pinBurned:
            return .needsPairing(candidate)
        case let .versionMismatch(supported, supportedMin):
            if manager.sessionCoordinator.lowerOfferOrFail(
                conn, intent: .userInitiated, offered: offered, supported: supported, supportedMin: supportedMin
            ) {
                return await attemptCustomProbe(conn: conn, candidate: candidate)
            }
            return .unreachable(detail: "Incompatible Satellite protocol version")
        case let .unreachable(detail):
            let failure = manager.pairingCoordinator.unreachableFailure(candidate, detail: detail)
            return .unreachable(detail: failure == .identityChanged ? "Security identity changed" : detail)
        }
    }

    private func resolveAddressForSatellite(host: String, isIpv6: Bool) async -> String? {
        var addr = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 {
            return host
        }
        if isIpv6 {
            return nil
        }
        return await address(of: host)
    }

    /// A lookup cannot be interrupted: whoever stops waiting for it leaves it to end by itself.
    private func address(of host: String) async -> String? {
        let waiting = TrackedLock<CheckedContinuation<String?, Never>?>(nil, "satellite.lookup")
        let answer: @Sendable (String?) -> Void = { address in
            let continuation = waiting.withLock { state in
                defer { state = nil }
                return state
            }
            continuation?.resume(returning: address)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.withLock { $0 = continuation }
                DispatchQueue.global(qos: .userInitiated).async { [lookup] in answer(lookup(host)) }
                if Task.isCancelled {
                    answer(nil)
                }
            }
        } onCancel: {
            answer(nil)
        }
    }
}

@Sendable
private func resolveIpv4Hostname(_ host: String) -> String? {
    var hints = addrinfo(
        ai_flags: 0,
        ai_family: AF_INET,
        ai_socktype: SOCK_DGRAM,
        ai_protocol: 0,
        ai_addrlen: 0,
        ai_canonname: nil,
        ai_addr: nil,
        ai_next: nil
    )
    var result: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, nil, &hints, &result)
    guard status == 0, let first = result else { return nil }
    defer { freeaddrinfo(result) }
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    while let node = cursor {
        if node.pointee.ai_family == AF_INET, let sa = node.pointee.ai_addr {
            var sin = sockaddr_in()
            memcpy(&sin, sa, min(MemoryLayout<sockaddr_in>.size, Int(node.pointee.ai_addrlen)))
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var rawAddr = sin.sin_addr
            if inet_ntop(AF_INET, &rawAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                return String(bytes: bytes, encoding: .utf8)
            }
        }
        cursor = node.pointee.ai_next
    }
    return nil
}

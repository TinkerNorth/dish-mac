// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

extension WifiConnectionManager {

    enum CustomProbeOutcome: Equatable {
        case connectedOrUpdated
        case needsPairing(DiscoveredServer)
        case ipv6Unsupported
        case unreachable(detail: String)
        case cancelled
    }

    /// Lightweight reachability check for D-98 `< 800 ms` parallel auto-probing.
    func isSatelliteReachable(host: String, controlPort: Int) async -> Bool {
        guard let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: false) else {
            return false
        }
        return await http.probeHostReachable(ip: resolvedIp, port: controlPort)
    }

    /// Probes a custom Satellite endpoint (`host[:port]` + optional `udpPort`),
    /// resolving DNS hostnames when needed, refreshing an already-paired entry,
    /// or reporting reachability so the UI opens pairing or keeps the form open.
    func probeAndConnectCustom(
        host: String,
        controlPort: Int,
        udpPort: Int,
        isIpv6: Bool
    ) async -> CustomProbeOutcome {
        if isIpv6 {
            return .ipv6Unsupported
        }
        guard let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: isIpv6) else {
            return Task.isCancelled ? .cancelled : .unreachable(detail: "Could not resolve \(host)")
        }
        guard !Task.isCancelled else { return .cancelled }
        let existing = matchingRememberedSatellite(ip: resolvedIp, udpPort: udpPort)
        let candidate = DiscoveredServer(
            name: existing?.name.isEmpty == false ? (existing?.name ?? host) : host,
            ip: resolvedIp,
            udpPort: udpPort,
            pairPort: controlPort,
            httpPort: controlPort,
            machineId: existing?.machineId ?? "",
            source: .manual
        )
        if let existing {
            let keyCount = await store.keyReader.pairingKeyHex(for: existing.id)?.count ?? 0
            guard !Task.isCancelled else { return .cancelled }
            if keyCount == 64 {
                return await probeKnownSatellite(candidate: candidate)
            }
        }
        return await probeNewSatellite(candidate: candidate)
    }

    /// Read-only TLS pin verifier for probing a replacement address: checks the
    /// presented certificate against `expectedPin` (the existing server's stored
    /// pin, or any pin already stored at the candidate host) WITHOUT writing to
    /// `pinVault`. Captures the presented fingerprint in memory so the caller
    /// commits it only after the probe succeeds and is not cancelled.
    func makeReadOnlyProbeVerifier(
        expectedPin: String?,
        presentedPin: LockedBox<String?>,
        mismatched: LockedBox<Bool>
    ) -> PinVerifier {
        let pins = store.pinVault
        return { host, der in
            let presented = sha256FingerprintHex(der)
            let baseline = expectedPin ?? pins.certPin(host: host)
            switch tofuVerdict(pinned: baseline, presented: presented) {
            case .trustFirstUse, .match:
                presentedPin.set(presented)
                return true
            case .mismatch:
                mismatched.set(true)
                return false
            }
        }
    }

    /// Probes a replacement address for a remembered Satellite before mutating
    /// stored rows, pairing keys, or TLS pins. Returns the updated stable ID on
    /// success; leaves the existing row and TLS pin untouched on any failure.
    func editRememberedAddress(
        connectionId: String,
        host: String,
        controlPort: Int,
        udpPort: Int,
        isIpv6: Bool
    ) async -> (outcome: CustomProbeOutcome, migratedId: String?) {
        if isIpv6 {
            return (.ipv6Unsupported, nil)
        }
        guard let resolvedIp = await resolveAddressForSatellite(host: host, isIpv6: isIpv6) else {
            return (Task.isCancelled ? .cancelled : .unreachable(detail: "Could not resolve \(host)"), nil)
        }
        guard !Task.isCancelled else { return (.cancelled, nil) }
        let existing = store.remembered().first { $0.id == connectionId }
        let existingServer = connections[connectionId]?.server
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
        let expectedPin = oldServer.flatMap { store.certPin(host: $0.ip) }
        let probeResult = await probeSatelliteReadOnly(candidate: candidate, expectedPin: expectedPin)
        guard !Task.isCancelled else { return (.cancelled, nil) }
        if probeResult.mismatched {
            return (.unreachable(detail: "Security identity changed"), nil)
        }
        guard probeResult.probe.reachable else {
            return (.unreachable(detail: probeResult.probe.error ?? "Server unreachable"), nil)
        }
        let endpointChanged = satelliteEndpointChanged(oldServer: oldServer, candidate: candidate)
        let needsClose = connections[connectionId]?.connectionId != nil && (candidate.id != connectionId || endpointChanged)
        let closeProof = needsClose ? await proofFor(connectionId) : nil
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
        let presentedPin = LockedBox<String?>(nil, name: "wifi.editProbe.pin")
        let mismatched = LockedBox<Bool>(false, name: "wifi.editProbe.mismatch")
        let verifier = makeReadOnlyProbeVerifier(
            expectedPin: expectedPin,
            presentedPin: presentedPin,
            mismatched: mismatched
        )
        let probeClient = PairingClient(pinVerifier: verifier)
        let probe = await probeClient.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: deviceId,
            deviceName: deviceName,
            pin: "",
            protocolVersion: ProtocolConstants.protocolVersion
        )
        return (probe, presentedPin.get(), mismatched.get())
    }

    private func commitEditedSatellite(
        oldId: String,
        candidate: DiscoveredServer,
        presentedPin: String?,
        endpointChanged: Bool,
        closeProof: String?
    ) {
        if candidate.id != oldId {
            let migratedSlots = connections[oldId]?.slotTable.slots.sorted { $0.value.controllerIndex < $1.value.controllerIndex } ?? []
            let close = closeLocally(oldId)
            if let close, let closeProof {
                sendClose(close, proof: closeProof)
            }
            store.replaceLegacyRow(oldId: oldId, with: candidate)
            store.migrateScreenGrant(from: oldId, to: candidate.id)
            persistProbedPinIfAbsent(presentedPin, host: candidate.ip)
            typeOverrides.migrateConnection(from: oldId, to: candidate.id)
            motionStatus.migrateConnection(from: oldId, to: candidate.id)
            applyAnswers.migrateConnection(from: oldId, to: candidate.id)
            clearStale(oldId)
            clearStale(candidate.id)
            clearRetry(oldId)
            removePooled(id: oldId)
            let newConn = pooledConnection(for: candidate)
            for (slotId, slot) in migratedSlots {
                let resolved = resolveControllerType(for: candidate.id, slotId: slotId, family: slot.family)
                newConn.attachSlot(slotId, controllerType: resolved, capabilities: slot.capabilities, family: slot.family)
            }
            connect(to: candidate, intent: .userInitiated)
            return
        }
        if endpointChanged {
            let close = closeLocally(oldId)
            if let close, let closeProof {
                sendClose(close, proof: closeProof)
            }
        }
        store.remember(candidate)
        persistProbedPinIfAbsent(presentedPin, host: candidate.ip)
        clearStale(oldId)
        connections[oldId]?.updateServer(candidate)
        connect(to: candidate, intent: .userInitiated)
    }

    private func persistProbedPinIfAbsent(_ presentedPin: String?, host: String) {
        if let presentedPin, store.certPin(host: host) == nil {
            store.setCertPin(host: host, fingerprintHex: presentedPin)
        }
    }

    private func matchingRememberedSatellite(ip: String, udpPort: Int) -> RememberedWifi? {
        store.remembered().first { $0.ip == ip && $0.udpPort == udpPort }
    }

    private func probeKnownSatellite(candidate: DiscoveredServer) async -> CustomProbeOutcome {
        let probe = await pairing.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: deviceId,
            deviceName: deviceName,
            pin: "",
            protocolVersion: ProtocolConstants.protocolVersion
        )
        guard !Task.isCancelled else { return .cancelled }
        guard probe.reachable || probe.httpStatus > 0 else {
            return .unreachable(detail: probe.error ?? "Server unreachable")
        }
        store.remember(candidate)
        connect(to: candidate, intent: .userInitiated)
        return .connectedOrUpdated
    }

    private func probeNewSatellite(candidate: DiscoveredServer) async -> CustomProbeOutcome {
        let conn = pooledConnection(for: candidate)
        conn.updateServer(candidate)
        return await attemptCustomProbe(conn: conn, candidate: candidate)
    }

    private func attemptCustomProbe(conn: WifiConnection, candidate: DiscoveredServer) async -> CustomProbeOutcome {
        let offered = conn.offeredProtocolVersion
        let pair = await pairing.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: deviceId,
            deviceName: deviceName,
            pin: "",
            protocolVersion: offered
        )
        guard !Task.isCancelled else { return .cancelled }
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            await adoptPairedKey(sharedKey, conn: conn, server: candidate)
            guard !Task.isCancelled else { return .cancelled }
            return .connectedOrUpdated
        case .authRequired, .pendingApproval, .pairingWindowClosed, .rateLimited, .pinBurned:
            return .needsPairing(candidate)
        case let .versionMismatch(supported, supportedMin):
            if lowerOfferOrFail(conn, intent: .userInitiated, offered: offered, supported: supported, supportedMin: supportedMin) {
                return await attemptCustomProbe(conn: conn, candidate: candidate)
            }
            return .unreachable(detail: "Incompatible Satellite protocol version")
        case let .unreachable(detail):
            let failure = unreachableFailure(candidate, detail: detail)
            let msg = failure == .identityChanged ? "Security identity changed" : detail
            return .unreachable(detail: msg)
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
        return await Task.detached(priority: .userInitiated) {
            resolveIpv4Hostname(host)
        }.value
    }
}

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

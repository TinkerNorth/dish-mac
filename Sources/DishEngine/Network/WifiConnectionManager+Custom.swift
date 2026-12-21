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
        let candidate = DiscoveredServer(
            name: existing?.name ?? existingServer?.name ?? host,
            ip: resolvedIp,
            udpPort: udpPort,
            pairPort: controlPort,
            httpPort: controlPort,
            machineId: existing?.machineId ?? existingServer?.machineId ?? "",
            source: .manual
        )
        let probe = await pairing.pair(
            ip: candidate.ip,
            port: candidate.pairPort,
            deviceId: deviceId,
            deviceName: deviceName,
            pin: "",
            protocolVersion: ProtocolConstants.protocolVersion
        )
        guard !Task.isCancelled else { return (.cancelled, nil) }
        guard probe.reachable || probe.httpStatus > 0 else {
            let failure = unreachableFailure(candidate, detail: probe.error ?? "Server unreachable")
            let detail = failure == .identityChanged ? "Security identity changed" : (probe.error ?? "Server unreachable")
            return (.unreachable(detail: detail), nil)
        }
        if candidate.id != connectionId {
            disconnect(id: connectionId)
            store.replaceLegacyRow(oldId: connectionId, with: candidate)
            removePooled(id: connectionId)
            connect(to: candidate, intent: .userInitiated)
            return (.connectedOrUpdated, candidate.id)
        }
        store.remember(candidate)
        connections[connectionId]?.updateServer(candidate)
        connect(to: candidate, intent: .userInitiated)
        return (.connectedOrUpdated, connectionId)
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
        case .authRequired, .pendingApproval:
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

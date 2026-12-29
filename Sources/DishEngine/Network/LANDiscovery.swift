// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation

/// Listens on UDP `:9879` for Satellite beacon broadcasts and returns every
/// unique `DiscoveredServer` heard within a timeout. Mirrors
/// `satellite_jni.cpp :: discoverServers`.
enum LANDiscovery {

    private struct BeaconEnvelope: Decodable {
        let service: String?
        let name: String?
        let udpPort: Int?
        let pairPort: Int?
        let httpPort: Int?
        let machineId: String?
        let macAddress: String?
    }

    static let defaultPort = 9879
    static let defaultTimeoutMs = 4000

    private static func bindAnyAddress(_ sock: Int32, port: Int) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bindRet = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bindRet >= 0
    }

    private static func configureReceiveSocket(port: Int) -> Int32? {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return nil }
        var reuse: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        // macOS requires SO_REUSEPORT as well for multiple listeners (plus it's
        // harmless if we're the only one).
        _ = setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))
        guard bindAnyAddress(sock, port: port) else {
            close(sock)
            return nil
        }
        var rtv = timeval(tv_sec: 0, tv_usec: 100_000)
        _ = setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
        return sock
    }

    private static func senderIp(from addr: inout sockaddr_in) -> String? {
        var ipBytes = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        _ = inet_ntop(AF_INET, &addr.sin_addr, &ipBytes, socklen_t(INET_ADDRSTRLEN))
        return String(bytes: ipBytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }

    /// Blocking — call from a background queue. The loop exits when cancelled
    /// or when the deadline is reached; each recv has a 100ms timeout so
    /// cancellation and quiet networks close the socket immediately.
    static func discover(
        port: Int = defaultPort,
        timeoutMs: Int = defaultTimeoutMs
    ) -> [DiscoveredServer] {
        guard !Task.isCancelled, let sock = configureReceiveSocket(port: port) else { return [] }
        defer { close(sock) }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        var seen = Set<String>()
        var result: [DiscoveredServer] = []
        var buf = [UInt8](repeating: 0, count: 1024)

        while !Task.isCancelled, Date() < deadline {
            var from = sockaddr_in()
            var fl = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = buf.withUnsafeMutableBufferPointer { bp -> Int in
                withUnsafeMutablePointer(to: &from) { fp in
                    fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.recvfrom(sock, bp.baseAddress, bp.count, 0, sa, &fl)
                    }
                }
            }
            if Task.isCancelled {
                break
            }
            guard bytesRead > 0,
                  let ip = senderIp(from: &from),
                  !seen.contains(ip),
                  let server = parseBeacon(data: Data(buf[0 ..< bytesRead]), ip: ip) else
            {
                continue
            }
            seen.insert(ip)
            result.append(server)
        }
        return result
    }

    /// Runs `discover` off the cooperative pool while forwarding structured Task cancellation.
    static func discoverAsync(
        port: Int = defaultPort,
        timeoutMs: Int = defaultTimeoutMs
    ) async -> [DiscoveredServer] {
        let task = Task.detached(priority: .utility) {
            discover(port: port, timeoutMs: timeoutMs)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The beacon JSON can contain extra fields (server version, etc.) so we
    /// decode leniently via `BeaconEnvelope`, verify `service == "satellite"`,
    /// and overlay the IP we observed.
    static func parseBeacon(json: String, ip: String) -> DiscoveredServer? {
        parseBeacon(data: Data(json.utf8), ip: ip)
    }

    static func parseBeacon(data: Data, ip: String) -> DiscoveredServer? {
        guard let beacon = try? JSONDecoder().decode(BeaconEnvelope.self, from: data),
              beacon.service == "satellite",
              let name = beacon.name, !name.isEmpty else { return nil }
        return DiscoveredServer(
            name: name,
            ip: ip,
            udpPort: beacon.udpPort ?? 9876,
            pairPort: beacon.pairPort ?? 9443,
            httpPort: beacon.httpPort ?? 9443,
            machineId: beacon.machineId ?? "",
            macAddress: beacon.macAddress
        )
    }
}

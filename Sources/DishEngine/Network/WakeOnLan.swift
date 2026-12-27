// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-config Wake-on-LAN (D-101): builds RFC-standard 102-byte magic packets
// (`6x 0xFF` + `16x 6-byte MAC`) and broadcasts them on UDP ports 9 and 7 to
// both `255.255.255.255` and the target IPv4's `/24` directed broadcast.

import Darwin
import Foundation

package enum WakeOnLan {
    package static let magicPacketBytes = 102
    static let ports: [UInt16] = [9, 7]

    /// Parses a colon- or hyphen-separated MAC address into 6 raw octets.
    package static func parseMacBytes(_ mac: String) -> [UInt8]? {
        let hex = mac.uppercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        var idx = hex.startIndex
        for _ in 0 ..< 6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx ..< next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return bytes
    }

    /// Builds the 102-byte Wake-on-LAN magic packet (`6x 0xFF` + `16x MAC`).
    package static func buildMagicPacket(macAddress: String) -> Data? {
        guard let mac = parseMacBytes(macAddress) else { return nil }
        var data = Data(capacity: magicPacketBytes)
        data.append(contentsOf: repeatElement(UInt8(0xFF), count: 6))
        for _ in 0 ..< 16 {
            data.append(contentsOf: mac)
        }
        return data
    }

    /// Computes a best-effort `/24` directed broadcast IPv4 for `ipAddress` (e.g. `192.168.1.255`).
    package static func directedBroadcastIpv4(for ipAddress: String?) -> String? {
        guard let ipAddress else { return nil }
        let parts = ipAddress.split(separator: ".")
        guard parts.count == 4,
              let first = UInt8(parts[0]),
              let second = UInt8(parts[1]),
              let third = UInt8(parts[2]),
              UInt8(parts[3]) != nil else { return nil }
        return "\(first).\(second).\(third).255"
    }

    /// Sends Wake-on-LAN magic packets to `255.255.255.255` and optional directed broadcast
    /// on both UDP ports 9 and 7. Returns true if at least one datagram was sent.
    @discardableResult
    package static func send(macAddress: String, ipAddress: String? = nil) -> Bool {
        guard let packet = buildMagicPacket(macAddress: macAddress) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var targets = ["255.255.255.255"]
        if let directed = directedBroadcastIpv4(for: ipAddress), directed != "255.255.255.255" {
            targets.append(directed)
        }
        var sentAny = false
        packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for host in targets {
                for port in ports {
                    var addr = sockaddr_in()
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = port.bigEndian
                    guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { continue }
                    let rc = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if rc == raw.count {
                        sentAny = true
                    }
                }
            }
        }
        return sentAny
    }
}

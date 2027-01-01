// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation

/// Sole owner of IPv4 hostname resolution (`getaddrinfo`) across Satellite and
/// Moonlight (`MAC-18`).
///
/// IPv4 dotted-quad literals return synchronously via `inet_pton` with zero
/// thread hops. Hostname lookups run off-main, respect Swift task cancellation,
/// and enforce a bounded request deadline so a stalled DNS server never wedges
/// a probe or stream attempt.
enum HostAddressResolver {
    static let defaultDeadlineSeconds: TimeInterval = 5.0

    /// True when `host` is already an IPv4 dotted-quad literal.
    static func isIPv4Literal(_ host: String) -> Bool {
        var addr = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    /// Resolves `host` to an IPv4 dotted-quad address string, respecting task
    /// cancellation and `deadline` (seconds).
    static func resolveIPv4(
        _ host: String,
        deadline: TimeInterval = defaultDeadlineSeconds,
        lookup: @escaping @Sendable (String) -> String? = systemLookupIPv4
    ) async -> String? {
        if isIPv4Literal(host) {
            return host
        }
        guard !Task.isCancelled else { return nil }
        let waiting = TrackedLock<CheckedContinuation<String?, Never>?>(nil, "network.hostLookup")
        let answer: @Sendable (String?) -> Void = { resolved in
            let continuation = waiting.withLock { state in
                defer { state = nil }
                return state
            }
            continuation?.resume(returning: resolved)
        }
        let deadlineNs = UInt64(max(0, deadline) * 1_000_000_000)
        let timeoutTask: Task<Void, Never>? = deadline > 0
            ? Task.detached(priority: .utility) {
                try? await Task.sleep(nanoseconds: deadlineNs)
                answer(nil)
            }
            : nil
        defer { timeoutTask?.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.withLock { $0 = continuation }
                DispatchQueue.global(qos: .userInitiated).async {
                    answer(lookup(host))
                }
                if Task.isCancelled {
                    answer(nil)
                }
            }
        } onCancel: {
            timeoutTask?.cancel()
            answer(nil)
        }
    }

    /// Resolves `host` and packs the resulting IPv4 address + `port` into a `sockaddr_in`.
    static func resolveIPv4SocketAddress(
        _ host: String,
        port: UInt16,
        deadline: TimeInterval = defaultDeadlineSeconds,
        lookup: @escaping @Sendable (String) -> String? = systemLookupIPv4
    ) async -> sockaddr_in? {
        if let literal = MediaUdpSocket.resolveIPv4(host: host, port: port) {
            return literal
        }
        guard let ip = await resolveIPv4(host, deadline: deadline, lookup: lookup) else {
            return nil
        }
        return MediaUdpSocket.resolveIPv4(host: ip, port: port)
    }

    /// Blocking POSIX `getaddrinfo` lookup restricted to `AF_INET`. Called only
    /// off-main through `resolveIPv4(_:deadline:lookup:)`.
    @Sendable
    static func systemLookupIPv4(_ host: String) -> String? {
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
            if node.pointee.ai_family == AF_INET,
               let sa = node.pointee.ai_addr,
               Int(node.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size
            {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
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
}

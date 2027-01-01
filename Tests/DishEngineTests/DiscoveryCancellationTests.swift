// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import XCTest
@testable import DishEngine

final class DiscoveryCancellationTests: XCTestCase {

    func testLanDiscoveryCancelsCooperativelyWithoutWaitingForTimeout() async throws {
        let port = try reserveEphemeralUdpPort()
        let lanTask = Task { await LANDiscovery.discoverAsync(port: port, timeoutMs: 4000) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let lanCancelStart = Date()
        lanTask.cancel()
        let lanResult = await lanTask.value
        let lanElapsed = Date().timeIntervalSince(lanCancelStart)
        XCTAssertEqual(lanResult, [])
        XCTAssertLessThan(lanElapsed, 1.0, "LANDiscovery must wake via 100ms SO_RCVTIMEO and close socket on cancel")
        XCTAssertTrue(canBindUdpPortExclusively(port), "cancelled LANDiscovery must release socket fd immediately")
    }

    func testABonjourScanCancelsCooperativelyWithoutWaitingForTimeout() async throws {
        try requireLiveNetwork()
        let bonjourTask = Task {
            await BonjourScan.discover(serviceType: "_dish-cancel-test._udp.", txtKeys: [], timeoutMs: 4000) { name, host, _ in
                (id: name, found: host)
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let bonjourCancelStart = Date()
        bonjourTask.cancel()
        let bonjourOutcome = await bonjourTask.value
        let bonjourElapsed = Date().timeIntervalSince(bonjourCancelStart)
        XCTAssertTrue(bonjourOutcome.found.isEmpty)
        XCTAssertLessThan(bonjourElapsed, 1.0, "BonjourScan.discover must resume immediately on cancellation")

        let preCancelledTask = Task { () -> BonjourScan.Outcome<String> in
            withUnsafeCurrentTask { $0?.cancel() }
            return await BonjourScan.discover(serviceType: "_dish-cancel-test._udp.", txtKeys: [], timeoutMs: 4000) { name, host, _ in
                (id: name, found: host)
            }
        }
        let preStart = Date()
        let preOutcome = await preCancelledTask.value
        XCTAssertTrue(preOutcome.found.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(preStart), 0.5)
    }

    private func reserveEphemeralUdpPort() throws -> Int {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        XCTAssertGreaterThanOrEqual(sock, 0)
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(sock, sa, &len)
            }
        }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    private func canBindUdpPortExclusively(_ port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        return withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}

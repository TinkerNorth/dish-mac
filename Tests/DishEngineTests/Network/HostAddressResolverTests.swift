// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// MAC-18: single cancellable, deadline-bounded IPv4 host resolution owner,
/// invoked once per Moonlight stream instead of repeated by control/pinger/video/audio.
final class HostAddressResolverTests: XCTestCase {

    func testIpv4LiteralReturnsImmediatelyWithoutCallingLookup() async {
        let calls = TestLockedBox(0, name: "test.resolver.literal")
        let result = await HostAddressResolver.resolveIPv4("192.0.2.42", deadline: 1.0) { _ in
            calls.mutate { $0 += 1 }
            return "198.51.100.1"
        }
        XCTAssertEqual(result, "192.0.2.42")
        XCTAssertEqual(calls.get(), 0)
    }

    func testHostnameCallsLookupOnceAndReturnsResolvedIp() async {
        let calls = TestLockedBox<[String]>([], name: "test.resolver.hostname")
        let result = await HostAddressResolver.resolveIPv4("living-room.local", deadline: 2.0) { host in
            calls.mutate { $0.append(host) }
            return "192.0.2.99"
        }
        XCTAssertEqual(result, "192.0.2.99")
        XCTAssertEqual(calls.get(), ["living-room.local"])
    }

    func testNonPositiveDeadlineReturnsNilImmediatelyWithoutCallingLookup() async {
        let calls = TestLockedBox(0, name: "test.resolver.nonPositive")
        for badDeadline: TimeInterval in [0, -0.5, -.infinity, .nan] {
            let result = await HostAddressResolver.resolveIPv4("nonpositive.local", deadline: badDeadline) { _ in
                calls.mutate { $0 += 1 }
                return "192.0.2.12"
            }
            XCTAssertNil(result, "deadline \(badDeadline) must expire immediately")
        }
        XCTAssertEqual(calls.get(), 0, "lookup must never run when deadline <= 0 or NaN")
    }

    func testAlreadyCancelledTaskReturnsNilWithoutCallingLookup() async {
        let calls = TestLockedBox(0, name: "test.resolver.preCancelled")
        let gate = AsyncStream<Void>.makeStream()
        let task = Task<String?, Never> {
            for await _ in gate.stream {}
            return await HostAddressResolver.resolveIPv4("precancelled.local", deadline: 5.0) { _ in
                calls.mutate { $0 += 1 }
                return "192.0.2.13"
            }
        }
        task.cancel()
        gate.continuation.finish()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(calls.get(), 0)
    }

    func testNearZeroDeadlineNeverHangsStuckLookup() async {
        let release = DispatchSemaphore(value: 0)
        defer {
            for _ in 0 ..< 20 {
                release.signal()
            }
        }
        let start = Date()
        for index in 0 ..< 20 {
            let result = await HostAddressResolver.resolveIPv4("tiny-\(index).local", deadline: 1e-6) { _ in
                _ = release.wait(timeout: .now() + 2.0)
                return "192.0.2.14"
            }
            XCTAssertNil(result, "tiny deadline must never lose timeout race (iteration \(index))")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "20 near-zero deadlines must finish promptly without hanging")
    }

    func testStuckLookupReturnsNilWhenDeadlineExpires() async {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let start = Date()
        let result = await HostAddressResolver.resolveIPv4("slow.local", deadline: 0.08) { _ in
            _ = release.wait(timeout: .now() + 2.0)
            return "192.0.2.10"
        }
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "deadline must bound stuck lookup")
    }

    func testStuckLookupReturnsNilPromptlyOnTaskCancellation() async {
        let entered = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        let task = Task<String?, Never> {
            await HostAddressResolver.resolveIPv4("cancelled.local", deadline: 5.0) { _ in
                entered.continuation.yield(())
                entered.continuation.finish()
                _ = release.wait(timeout: .now() + 2.0)
                return "192.0.2.11"
            }
        }
        for await _ in entered.stream {
            break
        }
        let cancelStart = Date()
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(cancelStart), 1.0, "cancellation must release caller immediately")
    }

    @MainActor
    func testMoonlightStreamResolvesHostnameOnceAndReusesIpAcrossPingerControlAndMedia() async {
        let defaults = makeDefaults()
        let hostStore = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Den", address: "den.local", uniqueId: "den-uid")
        hostStore.put(RememberedMoonlightHost(host: host, paired: true))

        let gateway = Self.makeStreamGateway()
        let edges = FakeMoonlightEdges()
        edges.ports = MoonlightStreamPorts(controlPort: 47999, videoPort: 47998, audioPort: 48000, connectData: 1, pingPayload: "")
        edges.resolveHandler = { _ in "192.0.2.88" }

        let manager = MoonlightConnectionManager(store: hostStore, gateway: gateway, identity: nil, edges: edges)
        manager.startScreenStream(
            hostId: host.id,
            appId: "1",
            appName: "Desktop",
            config: MoonlightStreamConfig(),
            frameMailbox: ScreenFrameMailbox()
        )
        await manager.awaitQuiet()

        XCTAssertEqual(edges.resolvedHosts, ["den.local"], "must resolve hostname strictly once per stream")
        XCTAssertEqual(edges.pingerAddresses, ["192.0.2.88"])
        XCTAssertEqual(edges.controlAddresses, ["192.0.2.88"])
        XCTAssertEqual(manager.connections[host.id]?.mediaSession?.address, "192.0.2.88")
        XCTAssertNotNil(manager.connections[host.id]?.mediaSession?.videoReceiver)
        XCTAssertNotNil(manager.connections[host.id]?.mediaSession?.audioReceiver)

        manager.stopScreenStream(hostId: host.id)
        await manager.awaitQuiet()
    }

    private static func makeStreamGateway() -> ScriptedMoonlightGateway {
        let gateway = ScriptedMoonlightGateway()
        let infoXml = "<root status_code=\"200\"><hostname>Den</hostname><uniqueid>den-uid</uniqueid>"
            + "<PairStatus>1</PairStatus><currentgame>0</currentgame><state>SUNSHINE_SERVER_FREE</state></root>"
        let appsXml = "<root status_code=\"200\"><App><ID>1</ID><AppTitle>Desktop</AppTitle></App></root>"
        let launchXml = "<root status_code=\"200\"><gamesession>1</gamesession><sessionUrl0>rtsp://den.local:48010</sessionUrl0></root>"
        gateway.answerPlain("/serverinfo", ScriptedMoonlightGateway.reply(infoXml))
        gateway.answerSecure("/serverinfo", ScriptedMoonlightGateway.reply(infoXml))
        gateway.answerSecure("/applist", ScriptedMoonlightGateway.reply(appsXml))
        gateway.answerSecure("/launch", ScriptedMoonlightGateway.reply(launchXml))
        return gateway
    }
}

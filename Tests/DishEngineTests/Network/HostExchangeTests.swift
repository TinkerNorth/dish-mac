// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTestSupport
import Network
import XCTest
@testable import DishEngine

/// Every way one exchange ends, against a host on this Mac's loopback.
@MainActor
final class HostExchangeTests: XCTestCase {

    private let queue = DispatchQueue(label: "dish.test.host-exchange")
    private var host: MoonlightLoopbackServer!

    override func setUp() async throws {
        try await super.setUp()
        host = MoonlightLoopbackServer()
        _ = try host.start()
    }

    override func tearDown() async throws {
        host.stop()
        try await super.tearDown()
    }

    /// The text of whatever came before the hang-up.
    private func ask(_ path: String, budget: TimeInterval = 10, maxBytes: Int = 4096) async -> String {
        let script = HostExchange<String>.Script(
            request: Data("GET \(path) HTTP/1.1\r\n\r\n".utf8),
            maxBytes: maxBytes,
            read: { received, closed in closed ? .done(String(bytes: received, encoding: .utf8) ?? "") : .incomplete },
            noAnswer: "no answer",
            tooLong: "too long"
        )
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: host.port) ?? .any)
        return await HostExchange.run(script, over: Outbound.hostConnection(to: endpoint, using: .tcp), budget: budget, on: queue)
    }

    func testTheAnswerIsWholeAtTheHangUp() async {
        host.answer("/text", .bytes(Data("hello".utf8)))
        let reply = await ask("/text")
        XCTAssertEqual(reply, "hello")
        XCTAssertEqual(host.requests, ["/text"])
    }

    /// The budget is the exchange's, not a read's: a host that keeps sending does not earn more of it.
    func testATrickleEndsWithTheBudget() async {
        host.answer("/trickle", .trickle)
        let started = ContinuousClock.now
        let reply = await ask("/trickle", budget: 0.4)
        let took = started.duration(to: .now)
        XCTAssertEqual(reply, "no answer")
        XCTAssertGreaterThanOrEqual(took, .milliseconds(400), "it was still coming")
        XCTAssertLessThan(took, .seconds(4))
    }

    func testACancelledExchangeEndsAtOnce() async {
        host.answer("/slow", .slow)
        let asking = Task { await ask("/slow") }
        let asked = await waitUntil { self.host.requests == ["/slow"] }
        XCTAssertTrue(asked)
        let started = ContinuousClock.now
        asking.cancel()
        let reply = await asking.value
        XCTAssertEqual(reply, "no answer")
        XCTAssertLessThan(started.duration(to: .now), .seconds(4), "not at the end of its ten seconds")
    }

    func testAnExchangeCancelledBeforeItStartsAsksNobody() async {
        let asking = Task { await ask("/text") }
        asking.cancel()
        let reply = await asking.value
        XCTAssertEqual(reply, "no answer")
        let asked = await waitUntil(timeout: 0.3) { !self.host.requests.isEmpty }
        XCTAssertFalse(asked, "a request would take a moment to get there")
    }

    func testMoreThanAHostMaySendIsTooLong() async {
        host.answer("/long", .bytes(Data(count: 65)))
        let reply = await ask("/long", maxBytes: 64)
        XCTAssertEqual(reply, "too long")
    }

    func testAHostThatBreaksOffIsNoAnswer() async {
        host.answer("/reset", .reset)
        let reply = await ask("/reset")
        XCTAssertEqual(reply, "no answer", "a close would have been an empty one")
        XCTAssertEqual(host.requests, ["/reset"])
    }

    func testAHostThatIsNotThereIsNoAnswer() async {
        host.stop()
        let started = ContinuousClock.now
        let reply = await ask("/text")
        XCTAssertEqual(reply, "no answer")
        XCTAssertLessThan(started.duration(to: .now), .seconds(4), "a refused connect fails at once")
    }
}

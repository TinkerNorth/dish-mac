// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTestSupport
import XCTest
@testable import DishCore
@testable import DishEngine

/// `X-19` Moonlight direct-send, overflow hand-off, deferred cold senders,
/// re-entrant callbacks, key wiping, atomic `Replug` crossfire, in-flight flush
/// teardown, and 40-iteration `B1` rapid `connect()`/`stop()` handshake-race tests.
final class MoonlightDirectSendTests: XCTestCase, PlaysMoonlightHost {

    let rikey = Data((0 ..< 16).map { UInt8($0 * 11 + 5) })

    func testHotInputSendsDirectlyOnCallingThreadWithZeroOverflowWakeups() async {
        let transport = FakeControlTransport()
        let session = makeSession(transport: transport)
        defer { session.stop(sendTermination: false) }
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        _ = transport.takeSent()

        sendAllHotInputKinds(on: session)
        let cmds = reliableCommands(in: transport.takeSent())
        XCTAssertEqual(cmds.count, 10, "hot inputs must flush directly on the calling thread before returning")
        XCTAssertEqual(session.overflowWakeupCount, 0, "uncontended direct sends must not wake the RX thread")
        XCTAssertEqual(session.reliableSlabFallbackCount, 0)
    }

    func testOverflowBeyondMaxPerCallWakesRxThreadAndDrainsAllItems() async {
        let park = FlushPark()
        let transport = FakeControlTransport()
        let session = makeSession(transport: transport, onBeforeFlush: park.hook)
        defer { session.stop(sendTermination: false) }
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        _ = transport.takeSent()

        let holderDone = park.parkHolder(session: session, rightX: 1)
        let totalExtra = MoonlightControlSession.maxPerCall + 5
        for idx in 2 ... (totalExtra + 1) {
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: Int16(idx)))
        }
        park.release()
        XCTAssertEqual(holderDone.wait(timeout: .now() + 2), .success)

        var seen: [DecodedEnetReliable] = []
        let drained = await waitUntil {
            seen += self.reliableCommands(in: transport.takeSent())
            return seen.count == totalExtra + 1
        }
        XCTAssertTrue(drained, "RX thread must wake on overflow and drain remaining items (got \(seen.count))")
        XCTAssertGreaterThanOrEqual(session.overflowWakeupCount, 1)
        XCTAssertEqual(seen.map(\.controlSeq), Array(0 ..< UInt32(totalExtra + 1)))
    }

    func testColdControlSendersUseDeferredHandoffWithoutBlockingOnHeldTurn() async {
        let park = FlushPark()
        let transport = FakeControlTransport()
        let session = makeSession(transport: transport, onBeforeFlush: park.hook)
        defer { session.stop(sendTermination: false) }
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        _ = transport.takeSent()

        let holderDone = park.parkHolder(session: session, rightX: 1)
        sendAllColdControlKinds(on: session)
        park.release()
        XCTAssertEqual(holderDone.wait(timeout: .now() + 2), .success)

        var seen: [DecodedEnetReliable] = []
        let delivered = await waitUntil {
            seen += self.reliableCommands(in: transport.takeSent())
            return seen.count == 9
        }
        XCTAssertTrue(delivered, "1 hot + 1 arrival + 2 replug + 1 battery + 4 video control = 9 (got \(seen.count))")
    }

    func testReentrantDirectSendInsideLinkUpAndEventCallbacksDoesNotDeadlock() async {
        let transport = FakeControlTransport()
        let sessionBox = TestLockedBox<MoonlightControlSession?>(nil)
        let linkUpCalled = AtomicBool(false)
        let eventCalled = AtomicBool(false)
        let session = MoonlightControlSession(
            rikey: rikey,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in
                eventCalled.set(true)
                sessionBox.get()?.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 200))
            },
            onClosed: {},
            hooks: MoonlightControlHooks(
                onLinkChanged: { connected in
                    guard connected else { return }
                    linkUpCalled.set(true)
                    sessionBox.get()?.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 100))
                },
                terminationAckTimeoutMs: 0
            )
        )
        sessionBox.set(session)
        defer { session.stop(sendTermination: false) }
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        session.flushEventsForTesting()
        XCTAssertTrue(linkUpCalled.get())

        transport.deliver(hostPacket(seq: 1, plaintext: makeRumblePlaintext(), hostSeq: 0))
        session.flushEnetForTesting()
        session.flushEventsForTesting()
        XCTAssertTrue(eventCalled.get())

        let sentPlaintexts = reliableCommands(in: transport.takeSent()).compactMap(\.plaintext)
        XCTAssertTrue(sentPlaintexts.contains(MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 100))))
        XCTAssertTrue(sentPlaintexts.contains(MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 200))))
    }

    func testUnkeyedRejectionAndStopKeyWipeAndStragglerIsolation() async {
        let unkeyedTransport = FakeControlTransport()
        let unkeyed = MoonlightControlSession(
            rikey: Data(),
            connectData: 0xFE88_1C39,
            transport: unkeyedTransport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in },
            onClosed: {}
        )
        XCTAssertFalse(unkeyed.hasKey)
        let unkeyedConnected = await unkeyed.connect()
        XCTAssertFalse(unkeyedConnected)
        unkeyed.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1))
        XCTAssertEqual(unkeyedTransport.takeSent(), [], "unkeyed session must transmit nothing")

        let cleared = AtomicBool(false)
        let aes = MoonlightControlCipher.aesGcm(rikey: rikey)
        let tracked = MoonlightControlCipher(hasKey: true, sealInto: aes.sealInto, open: aes.open, clear: { cleared.set(true) })
        let transport = FakeControlTransport()
        let session = MoonlightControlSession(
            cipher: tracked,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in },
            onClosed: {},
            hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0)
        )
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        XCTAssertTrue(session.isConnected)
        XCTAssertNotEqual(session.currentSession, 0)

        session.stop(sendTermination: true)
        XCTAssertFalse(session.isConnected)
        XCTAssertFalse(session.hasKey)
        XCTAssertEqual(session.currentSession, 0)
        XCTAssertEqual(session.state, .closed)
        XCTAssertTrue(cleared.get(), "stop() must invoke key-wipe cleanup")
        _ = transport.takeSent()
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1))
        XCTAssertEqual(transport.takeSent(), [], "post-stop straggler sends must be rejected")
    }

    func testAtomicReplugRemainsStrictlyConsecutiveUnderConcurrentMultiCrossfire() async {
        let transport = FakeControlTransport()
        let session = makeSession(transport: transport)
        defer { session.stop(sendTermination: false) }
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        _ = transport.takeSent()

        let arrival = MoonlightInput.PadArrival(controller: 1, type: 2, capabilities: 0xFF, supportedButtons: 0xF7FF)
        let expectedUnplug = MoonlightInput.controllerMulti(.init(controller: 1, activeMask: 0b0001))
        let expectedArrival = MoonlightInput.controllerArrival(arrival)
        let group = DispatchGroup()
        for pad in 0 ..< 2 {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                for frame in 0 ..< 60 {
                    session.sendControllerState(MoonlightInput.PadFrame(controller: UInt8(pad), activeMask: 0b0011, rightX: Int16(frame)))
                }
                group.leave()
            }
        }
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            for _ in 0 ..< 10 {
                session.sendControllerReplug(number: 1, otherPadsMask: 0b0001, arrival: arrival)
            }
            group.leave()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        session.flushEnetForTesting()

        let cmds = reliableCommands(in: transport.takeSent())
        XCTAssertEqual(cmds.count, 140)
        var replugPairs = 0
        for idx in cmds.indices where cmds[idx].plaintext == expectedUnplug {
            XCTAssertLessThan(idx + 1, cmds.count)
            XCTAssertEqual(cmds[idx + 1].plaintext, expectedArrival)
            XCTAssertEqual(cmds[idx + 1].reliableSequence, cmds[idx].reliableSequence &+ 1)
            XCTAssertEqual(cmds[idx + 1].controlSeq, cmds[idx].controlSeq &+ 1)
            replugPairs += 1
        }
        XCTAssertEqual(replugPairs, 10)
        XCTAssertEqual(session.reliableSlabFallbackCount, 0)
    }

    func testStopWaitsForInFlightFlushHolderBeforeDisconnecting() async {
        let park = FlushPark()
        let transport = FakeControlTransport()
        let session = makeSession(transport: transport, onBeforeFlush: park.hook)
        let ok = await connectSession(session, transport: transport)
        XCTAssertTrue(ok)
        _ = transport.takeSent()

        let holderDone = park.parkHolder(session: session, rightX: 77)
        let stopDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            session.stop(sendTermination: true)
            stopDone.signal()
        }
        XCTAssertEqual(stopDone.wait(timeout: .now() + 0.05), .timedOut, "stop() must wait for active turn holder")
        park.release()
        XCTAssertEqual(holderDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(stopDone.wait(timeout: .now() + 2), .success)

        let cmds = reliableCommands(in: transport.takeSent())
        XCTAssertEqual(cmds.compactMap(\.plaintext), [
            MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 77)),
            MoonlightInput.termination()
        ])
    }

    /// `B1` regression test (40 iterations): rapid `connect()` vs `stop()` racing
    /// `VERIFY_CONNECT` against a real `LoopbackMoonlightHost` must NEVER leave
    /// `isConnected == true` after `stop()` returns or fire post-stop `linkUp`.
    func testRapidStartStopHandshakeRaceNeverLeavesConnectedOrFiresPostStopLinkUp() async throws {
        let host = try LoopbackMoonlightHost(capacity: 4096)
        host.start()
        defer { host.stop() }
        for iteration in 0 ..< 40 {
            await runHandshakeRaceIteration(iteration, host: host)
        }
        await verifyCleanReconnectDelivery(host: host)
    }
}

extension MoonlightDirectSendTests {
    /// Review-55 `B1` + `B2` regression: failed/timed-out `connect()` dropped without
    /// explicit `stop()` must exit `dish.moonlight.enet`, deallocate, and wipe keys.
    func testFailedHandshakeWithoutExplicitStopExitsLoopDeallocatesAndWipesKeys() async {
        let clock = AtomicInt(100_000)
        let wiped = AtomicCounter()
        let transport = FakeControlTransport()
        weak var weakSession: MoonlightControlSession?
        do {
            let session = MoonlightControlSession(
                cipher: .aesGcm(rikey: rikey) { wiped.increment() },
                connectData: 0xFE88_1C39,
                transport: transport,
                now: { Int64(clock.get()) },
                random: { 7 },
                onEvent: { _ in },
                onClosed: {}
            )
            weakSession = session
            let task = Task { await session.connect() }
            let sent = await waitUntil { !transport.takeSent().isEmpty }
            XCTAssertTrue(sent)
            clock.set(100_000 + Int(MoonlightControlSession.handshakeTimeoutMs) + 1)
            let ok = await task.value
            XCTAssertFalse(ok)
        }
        let cleaned = await waitUntil(timeout: 1.5) { weakSession == nil && wiped.current() == 1 }
        XCTAssertTrue(cleaned, "failed handshake without stop() must exit loop thread, deallocate, and wipe keys")
    }

    /// Review-55 `B2` regression: dropping the last strong reference right after
    /// `beginStop()` must deallocate cleanly without UAF or the 2 s join stall.
    func testDroppingSessionRightAfterBeginStopDeallocatesCleanlyWithoutStall() async {
        for iteration in 0 ..< 10 {
            let wiped = AtomicCounter()
            let transport = FakeControlTransport()
            weak var weakSession: MoonlightControlSession?
            let startNs = DispatchTime.now().uptimeNanoseconds
            do {
                let session = MoonlightControlSession(
                    cipher: .aesGcm(rikey: rikey) { wiped.increment() },
                    connectData: 0xFE88_1C39,
                    transport: transport,
                    now: { 100_000 },
                    random: { 7 },
                    onEvent: { _ in },
                    onClosed: {},
                    hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0)
                )
                weakSession = session
                let ok = await connectSession(session, transport: transport)
                XCTAssertTrue(ok, "iteration \(iteration)")
                session.beginStop()
            }
            let cleaned = await waitUntil(timeout: 1.5) { weakSession == nil && wiped.current() == 1 }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
            XCTAssertTrue(cleaned, "iteration \(iteration): session must deallocate and wipe keys cleanly")
            XCTAssertLessThan(elapsedMs, 1500, "iteration \(iteration): deinit must not hit 2 s self-wait stall")
        }
    }
}

private extension MoonlightDirectSendTests {
    func makeSession(
        transport: FakeControlTransport,
        onBeforeFlush: (@Sendable () -> Void)? = nil
    ) -> MoonlightControlSession {
        MoonlightControlSession(
            rikey: rikey,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in },
            onClosed: {},
            hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0, onBeforeFlushForTesting: onBeforeFlush)
        )
    }

    func connectSession(_ session: MoonlightControlSession, transport: FakeControlTransport) async -> Bool {
        let task = Task { await session.connect() }
        let sentConnect = await waitUntil { !transport.takeSent().isEmpty }
        guard sentConnect else {
            session.stop(sendTermination: false)
            _ = await task.value
            return false
        }
        transport.deliver(verifyConnect())
        return await task.value
    }

    func sendAllHotInputKinds(on session: MoonlightControlSession) {
        let touch = MoonlightTouchEmission(event: MoonlightTouchEvent.down, pointerId: 1, x: 0.5, y: 0.5, pressure: 1)
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 42))
        session.sendControllerMotion(controller: 0, type: MoonlightMotionType.gyro, x: 1, y: 2, z: 3)
        session.sendControllerTouch(controller: 0, emission: touch)
        session.sendKeyboard(down: true, keyCode: 0x41, modifiers: 0)
        session.sendMouseMoveRel(deltaX: 3, deltaY: -4)
        session.sendMouseMoveAbs(x: 100, y: 200, referenceWidth: 1920, referenceHeight: 1080)
        session.sendMouseButton(down: true, button: MoonlightMouseButton.left)
        session.sendMouseScroll(amount: 120)
        session.sendMouseHScroll(amount: -60)
        session.sendUtf8Text("hi")
    }

    func sendAllColdControlKinds(on session: MoonlightControlSession) {
        let arrival = MoonlightInput.PadArrival(controller: 0, type: 2, capabilities: 0xFF, supportedButtons: 0xF7FF)
        let fec = MoonlightInput.FrameFecStatus(
            frameIndex: 1,
            highestReceivedSeq: 2,
            nextContiguousSeq: 3,
            missingPacketsBeforeHighest: 0,
            totalDataPackets: 2,
            totalParityPackets: 1,
            receivedDataPackets: 2,
            receivedParityPackets: 1,
            fecPercentage: 10,
            multiFecBlockIndex: 0
        )
        session.sendControllerArrival(arrival)
        session.sendControllerReplug(number: 0, otherPadsMask: 0, arrival: arrival)
        session.sendControllerBattery(controller: 0, state: MoonlightBatteryState.charging, percentage: 75)
        session.sendRequestIdr()
        session.sendInvalidateReferenceFrames(firstFrame: 4, lastFrame: 5)
        session.sendFrameFecStatus(fec)
        session.sendControlPlaintext(MoonlightInput.requestIdr())
    }

    func makeRumblePlaintext() -> Data {
        var writer = ByteWriter(capacity: 14)
        writer.u16LE(MoonlightProtocol.eventRumbleData)
        writer.u16LE(10)
        writer.u32LE(0)
        writer.u16LE(0)
        writer.u16LE(1000)
        writer.u16LE(2000)
        return writer.data
    }

    func runHandshakeRaceIteration(_ iteration: Int, host: LoopbackMoonlightHost) async {
        let transport = UdpControlTransport(address: "127.0.0.1", port: host.port)
        let started = await transport.start()
        XCTAssertTrue(started, "iteration \(iteration)")
        let stopReturned = AtomicBool(false)
        let linkUpCount = AtomicCounter()
        let postStopLinkUp = AtomicCounter()
        let session = MoonlightControlSession(
            rikey: host.rikey,
            connectData: 0x1234_5678,
            transport: transport,
            now: { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
            onEvent: { _ in },
            onClosed: {},
            hooks: MoonlightControlHooks(
                onLinkChanged: { connected in
                    guard connected else { return }
                    linkUpCount.increment()
                    if stopReturned.get() {
                        postStopLinkUp.increment()
                    }
                },
                terminationAckTimeoutMs: 50
            )
        )
        let connectTask = Task { await session.connect() }
        let delayUs = UInt64((iteration % 8) * 50)
        if delayUs > 0 {
            try? await Task.sleep(nanoseconds: delayUs * 1000)
        }
        session.stop(sendTermination: iteration % 2 == 0)
        stopReturned.set(true)
        let didConnect = await connectTask.value
        XCTAssertFalse(session.isConnected, "iteration \(iteration): isConnected must be false after stop()")
        XCTAssertEqual(session.state, .closed, "iteration \(iteration)")
        XCTAssertEqual(session.currentSession, 0, "iteration \(iteration)")
        XCTAssertFalse(session.hasKey, "iteration \(iteration): key must be wiped on stop()")
        XCTAssertEqual(postStopLinkUp.current(), 0, "iteration \(iteration): spurious post-stop linkUp")
        if !didConnect {
            XCTAssertEqual(linkUpCount.current(), 0, "iteration \(iteration): failed connect must never fire linkUp")
        }
    }

    func verifyCleanReconnectDelivery(host: LoopbackMoonlightHost) async {
        host.clear()
        let finalTransport = UdpControlTransport(address: "127.0.0.1", port: host.port)
        let started = await finalTransport.start()
        XCTAssertTrue(started)
        let finalSession = MoonlightControlSession(
            rikey: host.rikey,
            connectData: 0x1234_5678,
            transport: finalTransport,
            now: { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
            onEvent: { _ in },
            onClosed: {}
        )
        let connected = await finalSession.connect()
        XCTAssertTrue(connected, "clean reconnect after handshake-race storm must succeed")
        for seq in 1 ... 10 {
            finalSession.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: Int16(seq)))
        }
        var seen: [LoopbackMoonlightHost.Received] = []
        let delivered = await waitUntil {
            seen += host.take()
            return seen.filter { $0.inputType == MoonlightInputType.controllerMulti }.count == 10
        }
        finalSession.stop()
        XCTAssertTrue(delivered, "all 10 frames must arrive after clean reconnect")
    }
}

private final class FlushPark: Sendable {
    private let entered = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)
    private let armed = AtomicBool(false)
    private let firstHit = AtomicBool(true)

    var hook: @Sendable () -> Void {
        { [self] in
            if armed.get(), firstHit.getAndSet(false) {
                entered.signal()
                released.wait()
            }
        }
    }

    func parkHolder(session: MoonlightControlSession, rightX: Int16) -> DispatchSemaphore {
        armed.set(true)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: rightX))
            done.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        return done
    }

    func release() {
        released.signal()
    }
}

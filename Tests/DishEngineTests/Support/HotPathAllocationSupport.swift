// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Shared fixtures and baselines for `HotPathAllocationTests` (Satellite, Screen, and Moonlight).
enum HotPathAllocationSupport {
    struct ScreenFixtures {
        let videoInner: Data
        let audioInner: Data
        let key: SymmetricKey
        let sealed: Data
        let shard0: ScreenVideoPacket
        let shard1: ScreenVideoPacket
        let shard2: ScreenVideoPacket
    }

    static func makeScreenFixtures() throws -> ScreenFixtures {
        let payload = Data(repeating: 0xAB, count: 1000)
        let makePacket: (UInt16) -> ScreenVideoPacket = { shard in
            ScreenVideoPacket(
                flags: .keyframe,
                frame: 1,
                refFrame: 0,
                frameBytes: 4000,
                dataShards: 4,
                parityShards: 0,
                shard: shard,
                sendTimeUs: 1000,
                captureAgeUs: 500,
                payload: payload
            )
        }
        let videoInner = ScreenWire.encodeVideo(makePacket(0))
        let audioInner = ScreenWire.encodeAudio(
            ScreenAudioPacket(
                flags: .redundant,
                seq: 7,
                sendTimeUs: 2000,
                captureAgeUs: 200,
                primary: Data(repeating: 0x55, count: 60),
                previous: Data(repeating: 0x66, count: 60)
            )
        )
        let key = SymmetricKey(data: Data(repeating: 0x42, count: 32))
        let sealed = try MediaCrypto.sealDatagram(
            aead: .chacha20poly1305,
            key: key,
            streamId: 0x1122_3344,
            packetNumber: 1,
            inner: videoInner
        )
        let shard0 = try XCTUnwrap(ScreenWire.decodeVideo(videoInner))
        return ScreenFixtures(
            videoInner: videoInner,
            audioInner: audioInner,
            key: key,
            sealed: sealed,
            shard0: shard0,
            shard1: makePacket(1),
            shard2: makePacket(2)
        )
    }

    static func warmScreenHotPath(
        fixtures: ScreenFixtures,
        replay: inout ReplayWindow,
        store: inout FrameStore
    ) throws {
        _ = ScreenWire.decodeVideo(fixtures.videoInner)
        _ = ScreenWire.decodeAudio(fixtures.audioInner)
        _ = try MediaCrypto.openDatagram(
            fixtures.sealed,
            aead: .chacha20poly1305,
            key: fixtures.key,
            expectedStreamId: 0x1122_3344
        )
        replay.commit(1, nowUs: 1000)
        _ = store.ingestVideo(fixtures.shard0, arrivalUs: 1000)
    }

    static func measureRawChaChaOpenAllocations(rawSealed: UnsafeRawBufferPointer, key: SymmetricKey) -> Int64 {
        let aad = UnsafeRawBufferPointer(rebasing: rawSealed[..<ScreenMediaConstants.clearHeaderBytes])
        let boxStart = ScreenMediaConstants.clearHeaderBytes
        let tagStart = rawSealed.count - ScreenMediaConstants.authTagBytes
        let ciphertext = UnsafeRawBufferPointer(rebasing: rawSealed[boxStart ..< tagStart])
        let tag = UnsafeRawBufferPointer(rebasing: rawSealed[tagStart...])
        var nonce: (UInt32, UInt32, UInt32) = (0, 0, UInt32(1).bigEndian)
        return withUnsafeBytes(of: &nonce) { nonceBuf in
            MallocProbe.measureAllocations {
                _ = try? ChaChaPoly.open(
                    ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonceBuf), ciphertext: ciphertext, tag: tag),
                    using: key,
                    authenticating: aad
                )
            }
        }
    }

    static func measureRawChaChaSealAllocations(
        plaintext: UnsafeRawBufferPointer,
        key: SymmetricKey,
        token: UInt32,
        iterations: Int
    ) -> Int64 {
        var nonce: (UInt32, UInt32, UInt32) = (0, 0, UInt32(1).bigEndian)
        var aad = token.bigEndian
        return withUnsafeBytes(of: &nonce) { nonceBuf in
            withUnsafeBytes(of: &aad) { aadBuf in
                MallocProbe.measureAllocations {
                    var iter = 0
                    while iter < iterations {
                        _ = try? ChaChaPoly.seal(
                            plaintext,
                            using: key,
                            nonce: ChaChaPoly.Nonce(data: nonceBuf),
                            authenticating: aadBuf
                        )
                        iter += 1
                    }
                }
            }
        }
    }

    static func measureRawAesGcmSealAllocations(
        plaintext: UnsafeRawBufferPointer,
        key: SymmetricKey,
        iterations: Int
    ) -> Int64 {
        var ivWords: (UInt64, UInt64) = (UInt64(1).littleEndian, 0)
        return withUnsafeBytes(of: &ivWords) { ivBuf in
            MallocProbe.measureAllocations {
                var iter = 0
                while iter < iterations {
                    if let nonce = try? AES.GCM.Nonce(data: ivBuf) {
                        _ = try? AES.GCM.seal(plaintext, using: key, nonce: nonce)
                    }
                    iter += 1
                }
            }
        }
    }

    static func makeStubSealedSender(
        sendCounter: AtomicWord,
        seals: AtomicCounter,
        sends: AtomicCounter
    ) -> SatelliteSender {
        let sender = SatelliteSender(
            capacity: 256,
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { _, _, count, _, _, _ in
                sends.increment()
                return count
            },
            sealDatagram: { plaintext, box, _, _, _ in
                seals.increment()
                if let src = plaintext.baseAddress, let dst = box.baseAddress {
                    memmove(dst, src, plaintext.count)
                }
                return plaintext.count + ProtocolConstants.authTagSize
            }
        )
        let gen = SessionGeneration(key: SymmetricKey(data: Data(repeating: 0x22, count: 32)), token: 7)
        var dest = sockaddr_in()
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(9).bigEndian
        _ = inet_pton(AF_INET, "127.0.0.1", &dest.sin_addr)
        sender.rekey(generation: gen)
        _ = sender.open(fd: 0, dest: dest)
        return sender
    }

    static func makeStubMoonlightSession(
        seals: AtomicCounter,
        transport: ZeroAllocControlTransport
    ) -> MoonlightControlSession {
        let stubCipher = MoonlightControlCipher(
            hasKey: true,
            sealInto: { _, plaintext, output in
                seals.increment()
                let total = MoonlightControlPacket.overheadLength + plaintext.count
                guard output.count >= total else { return nil }
                if let src = plaintext.baseAddress, let dst = output.baseAddress {
                    memmove(dst.advanced(by: MoonlightControlPacket.overheadLength), src, plaintext.count)
                }
                return total
            },
            open: { _ in .malformed }
        )
        return MoonlightControlSession(
            cipher: stubCipher,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in },
            onClosed: {},
            hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0)
        )
    }

    /// Connects a `MoonlightControlSession` synchronously against a stub transport
    /// by answering its `CONNECT` with a synthetic `VERIFY_CONNECT` (zero socket I/O).
    static func connectMoonlightSync(
        session: MoonlightControlSession,
        transport: ZeroAllocControlTransport
    ) -> Bool {
        let connected = AtomicBool(false)
        let settled = DispatchSemaphore(value: 0)
        Task {
            let ok = await session.connect()
            connected.set(ok)
            settled.signal()
        }
        guard transport.waitForConnectSent(timeoutSeconds: 2.0) else { return false }
        transport.deliver(makeVerifyConnect(connectId: 7))
        guard settled.wait(timeout: .now() + 2.0) == .success else { return false }
        return connected.get()
    }

    static func makeVerifyConnect(connectId: UInt32) -> Data {
        var writer = ByteWriter(capacity: 48)
        writer.u16BE(0x8FFF)
        writer.u16BE(0x1111)
        EnetWire.commandHeader(
            &writer,
            command: EnetProtocol.commandVerifyConnect | EnetProtocol.flagAcknowledge,
            channel: 0xFF,
            reliableSequence: 1
        )
        writer.u16BE(0x42)
        writer.u8(2)
        writer.u8(2)
        writer.u32BE(1400)
        writer.u32BE(65536)
        writer.u32BE(1)
        writer.u32BE(0)
        writer.u32BE(0)
        writer.u32BE(5000)
        writer.u32BE(2)
        writer.u32BE(2)
        writer.u32BE(connectId)
        return writer.data
    }
}

/// Zero-allocation `MoonlightControlTransport` for Darwin `malloc_logger` hot-path tests.
final class ZeroAllocControlTransport: MoonlightControlTransport, @unchecked Sendable {
    let rawSends = AtomicCounter()
    private let connectSent = DispatchSemaphore(value: 0)
    private let connectSignaled = AtomicBool(false)
    private let handlerLock = NSLock()
    private var handler: (@Sendable (Data) -> Void)?

    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void) {
        handlerLock.lock()
        handler = handle
        handlerLock.unlock()
    }

    func send(_: Data) {
        if !connectSignaled.getAndSet(true) {
            connectSent.signal()
        }
    }

    func send(_: UnsafeRawBufferPointer) {
        rawSends.increment()
    }

    func close() {}

    func waitForConnectSent(timeoutSeconds: Double) -> Bool {
        connectSent.wait(timeout: .now() + timeoutSeconds) == .success
    }

    func deliver(_ datagram: Data) {
        handlerLock.lock()
        let callback = handler
        handlerLock.unlock()
        callback?(datagram)
    }
}

final class CountingInputSink: InputSink, @unchecked Sendable {
    let count = AtomicCounter()

    func sendReport(_: GamepadReport) {
        count.increment()
    }

    func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
    func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
    func sendBattery(level _: UInt8, status _: BatteryStatus) {}
}

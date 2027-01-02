// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// The datagram plumbing under the session: a connected BSD UDP socket in production.
protocol MoonlightControlTransport: AnyObject, Sendable {
    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void)
    func send(_ datagram: Data)
    func send(_ bytes: UnsafeRawBufferPointer)
    func close()
}

extension MoonlightControlTransport {
    func send(_ bytes: UnsafeRawBufferPointer) {
        send(Data(bytes))
    }
}

/// Buffer-to-buffer Moonlight control-packet seal signature (zero Dish heap allocs).
typealias MoonlightSealInto = @Sendable (
    _ seq: UInt32,
    _ plaintext: UnsafeRawBufferPointer,
    _ output: UnsafeMutableRawBufferPointer
) -> Int?

/// Optional lifecycle and testing hooks for `MoonlightControlSession`.
struct MoonlightControlHooks: Sendable {
    var onLinkChanged: (@Sendable (Bool) -> Void)?
    var terminationAckTimeoutMs: Int64 = MoonlightControlSession.defaultTerminationAckTimeoutMs
    var onBeforeFlushForTesting: (@Sendable () -> Void)?
}

/// The control stream's crypto under one session's key: buffer-in-place seal
/// under the turn-serialized outbound sequence, and inbound open outside the turn.
struct MoonlightControlCipher: Sendable {
    static let rikeyByteCount = 16

    let hasKey: Bool
    let sealInto: MoonlightSealInto
    let open: @Sendable (_ packet: Data) -> MoonlightControlPacket.Opened
    let clear: (@Sendable () -> Void)?

    init(
        hasKey: Bool = true,
        sealInto: @escaping MoonlightSealInto,
        open: @escaping @Sendable (_ packet: Data) -> MoonlightControlPacket.Opened,
        clear: (@Sendable () -> Void)? = nil
    ) {
        self.hasKey = hasKey
        self.sealInto = sealInto
        self.open = open
        self.clear = clear
    }

    init(
        seal: @escaping @Sendable (_ seq: UInt32, _ plaintext: Data) -> Data?,
        open: @escaping @Sendable (_ packet: Data) -> MoonlightControlPacket.Opened
    ) {
        hasKey = true
        sealInto = { seq, plaintext, output in
            guard let framed = seal(seq, Data(plaintext)), framed.count <= output.count else { return nil }
            _ = framed.copyBytes(to: output)
            return framed.count
        }
        self.open = open
        clear = nil
    }

    /// AES-128-GCM under the 16-byte rikey; rejects missing or wrong-size keys.
    /// `SymmetricKey` keeps key material in CryptoKit `SecureBytes` (wiped on release).
    static func aesGcm(rikey: Data, clear: (@Sendable () -> Void)? = nil) -> MoonlightControlCipher {
        guard rikey.count == rikeyByteCount else {
            return unkeyed
        }
        let key = SymmetricKey(data: rikey)
        return MoonlightControlCipher(
            hasKey: true,
            sealInto: { seq, plaintext, output in
                MoonlightControlPacket.seal(plaintext, into: output, key: key, seq: seq)
            },
            open: { packet in
                MoonlightControlPacket.open(key: key, packet: packet)
            },
            clear: clear
        )
    }

    static let unkeyed = MoonlightControlCipher(
        hasKey: false,
        sealInto: { _, _, _ in nil },
        open: { _ in .forged }
    )
}

final class InboundDatagramBox: Sendable {
    let datagram: Data

    init(_ datagram: Data) {
        self.datagram = datagram
    }
}

final class InboundCipherBox: Sendable {
    let cipher: MoonlightControlCipher

    init(_ cipher: MoonlightControlCipher) {
        self.cipher = cipher
    }
}

final class DisconnectReasonBox: Sendable {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}

/// Inline value container for `MoonlightControlSession`'s padded atomic state
/// and link counters (zero extra locks or heap objects).
struct MoonlightControlAtomics: Sendable {
    let stateWord = AtomicWord.allocatePadded(Int64(MoonlightControlSession.State.idle.rawValue))
    let sessionWord = AtomicWord.allocatePadded(0)
    let acksSentWord = AtomicWord.allocatePadded(0)
    let retransmitsWord = AtomicWord.allocatePadded(0)
    let unknownCommandsWord = AtomicWord.allocatePadded(0)
    let lastPingMsWord = AtomicWord.allocatePadded(0)
    let loopThreadId = AtomicWord.allocatePadded(0)
    let overflowWakeupsWord = AtomicWord.allocatePadded(0)

    func deallocate() {
        stateWord.deallocatePadded()
        sessionWord.deallocatePadded()
        acksSentWord.deallocatePadded()
        retransmitsWord.deallocatePadded()
        unknownCommandsWord.deallocatePadded()
        lastPingMsWord.deallocatePadded()
        loopThreadId.deallocatePadded()
        overflowWakeupsWord.deallocatePadded()
    }
}

/// Inline value container for lock-free lifecycle flags on `MoonlightControlSession`.
struct MoonlightControlFlags: Sendable {
    let hasKey = AtomicBool(false)
    let connected = AtomicBool(false)
    let running = AtomicBool(false)
    let stopRequested = AtomicBool(false)
    let loopStarted = AtomicBool(false)
    let finishClaimed = AtomicBool(false)
}

/// Side effects accumulated inside `TurnQueue`'s `taken` turn and dispatched
/// strictly outside `taken` (preventing callback re-entrancy deadlocks).
struct MoonlightLoopStep {
    var receivedPayloads: [Data] = []
    var settledHandshake: (CheckedContinuation<Bool, Never>, Bool)?
    var justConnected = false
    var lostLink = false
    var moreRxWork = false
    var isConnecting = false
}

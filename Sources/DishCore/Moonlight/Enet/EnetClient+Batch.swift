// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-allocation preallocated reliable-command slab and per-turn coalescing
// datagram flush buffer for `EnetClient`. Single-owner (serialized under
// `TurnQueue`'s `taken` token in `MoonlightControlSession`).

import Foundation

/// Preallocated retransmit slab + coalescing UDP flush buffer owned by one `EnetClient`.
final class EnetReliableSlab {
    static let slotCapacity = 256
    static let maxCommandBytes = 144
    static let headerLength = 4
    static let flushBufferBytes = Int(EnetProtocol.maximumMtu)

    struct SlotEntry {
        var active = false
        var channel: UInt8 = 0
        var reliableSequence: UInt16 = 0
        var length: UInt16 = 0
        var sentAtMs: Int64 = 0
        var sendAttempts = 0
        var roundTripTimeout: Int64 = 0
    }

    let storage: UnsafeMutableRawPointer
    let flushBuffer: UnsafeMutableRawPointer
    let entries: UnsafeMutablePointer<SlotEntry>
    let freeStack: UnsafeMutablePointer<Int>
    let activeIndices: UnsafeMutablePointer<Int>

    var freeCount: Int
    var activeCount = 0
    var flushLength = 0
    var flushTimeMs: Int64 = 0
    var fallbackCount = 0
    var pendingFallback: [Data] = []

    init() {
        let storageBytes = Self.slotCapacity * Self.maxCommandBytes
        storage = UnsafeMutableRawPointer.allocate(byteCount: storageBytes, alignment: 16)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: storageBytes)

        flushBuffer = UnsafeMutableRawPointer.allocate(byteCount: Self.flushBufferBytes, alignment: 16)
        flushBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: Self.flushBufferBytes)

        entries = UnsafeMutablePointer<SlotEntry>.allocate(capacity: Self.slotCapacity)
        entries.initialize(repeating: SlotEntry(), count: Self.slotCapacity)

        freeStack = UnsafeMutablePointer<Int>.allocate(capacity: Self.slotCapacity)
        activeIndices = UnsafeMutablePointer<Int>.allocate(capacity: Self.slotCapacity)
        for index in 0 ..< Self.slotCapacity {
            freeStack.advanced(by: index).initialize(to: Self.slotCapacity - 1 - index)
            activeIndices.advanced(by: index).initialize(to: 0)
        }
        freeCount = Self.slotCapacity
    }

    deinit {
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: Self.slotCapacity * Self.maxCommandBytes)
        flushBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: Self.flushBufferBytes)
        storage.deallocate()
        flushBuffer.deallocate()
        entries.deinitialize(count: Self.slotCapacity)
        entries.deallocate()
        freeStack.deinitialize(count: Self.slotCapacity)
        freeStack.deallocate()
        activeIndices.deinitialize(count: Self.slotCapacity)
        activeIndices.deallocate()
    }

    func slotBase(_ slotIndex: Int) -> UnsafeMutableRawPointer {
        storage.advanced(by: slotIndex * Self.maxCommandBytes)
    }

    func allocateSlot(
        channel: UInt8,
        sequence: UInt16,
        commandLength: Int,
        sentAtMs: Int64,
        roundTripTimeout: Int64
    ) -> Int? {
        guard commandLength <= Self.maxCommandBytes, freeCount > 0 else { return nil }
        freeCount -= 1
        let slotIndex = freeStack[freeCount]
        entries[slotIndex] = SlotEntry(
            active: true,
            channel: channel,
            reliableSequence: sequence,
            length: UInt16(commandLength),
            sentAtMs: sentAtMs,
            sendAttempts: 1,
            roundTripTimeout: roundTripTimeout
        )
        activeIndices[activeCount] = slotIndex
        activeCount += 1
        return slotIndex
    }

    func acknowledge(channel: UInt8, sequence: UInt16) -> Bool {
        var idx = 0
        while idx < activeCount {
            let slotIndex = activeIndices[idx]
            if entries[slotIndex].channel == channel, entries[slotIndex].reliableSequence == sequence {
                entries[slotIndex].active = false
                freeStack[freeCount] = slotIndex
                freeCount += 1
                activeCount -= 1
                if idx < activeCount {
                    activeIndices[idx] = activeIndices[activeCount]
                }
                return true
            }
            idx += 1
        }
        return false
    }

    func hasPending(channel: UInt8, sequence: UInt16) -> Bool {
        var idx = 0
        while idx < activeCount {
            let entry = entries[activeIndices[idx]]
            if entry.channel == channel, entry.reliableSequence == sequence {
                return true
            }
            idx += 1
        }
        return false
    }

    func wipe(_ zero: (UnsafeMutableRawPointer, Int) -> Void) {
        zero(storage, Self.slotCapacity * Self.maxCommandBytes)
        zero(flushBuffer, Self.flushBufferBytes)
        flushLength = 0
        activeCount = 0
        freeCount = Self.slotCapacity
        for index in 0 ..< Self.slotCapacity {
            entries[index].active = false
            freeStack[index] = Self.slotCapacity - 1 - index
            activeIndices[index] = 0
        }
        pendingFallback.removeAll(keepingCapacity: false)
    }
}

package extension EnetClient {
    var reliableSlabFallbackCount: Int {
        slab.fallbackCount
    }

    var lastChannelReliableSequence: UInt16 {
        peer.channelReliableSequence
    }

    /// Queues one reliable payload on channel 0 into the preallocated retransmit
    /// slab and coalescing datagram buffer (0 heap allocations in steady state).
    /// Flushes the current datagram early only if appending would exceed `peer.mtu`.
    @discardableResult
    func queueReliable(
        payload: UnsafeRawBufferPointer,
        flushIfFull: (UnsafeRawBufferPointer) -> Void
    ) -> Bool {
        guard state == .connected else { return false }
        let commandLength = EnetProtocol.sendReliableHeaderLength + payload.count
        let mtuLimit = min(Int(peer.mtu), EnetReliableSlab.flushBufferBytes)
        if slab.flushLength > EnetReliableSlab.headerLength, slab.flushLength + commandLength > mtuLimit {
            flushPending(send: flushIfFull)
        }
        peer.channelReliableSequence &+= 1
        let seq = peer.channelReliableSequence
        let time = slab.flushLength > 0 ? slab.flushTimeMs : now()
        if let slotIndex = slab.allocateSlot(
            channel: EnetProtocol.dataChannel,
            sequence: seq,
            commandLength: commandLength,
            sentAtMs: time,
            roundTripTimeout: peerRoundTripTimeout()
        ) {
            let slotPtr = slab.slotBase(slotIndex)
            Self.writeReliableCommand(into: slotPtr, sequence: seq, payload: payload)
            appendCommandToFlush(slotPtr, length: commandLength, at: time, mtuLimit: mtuLimit, flushIfFull: flushIfFull)
            return true
        }
        return queueReliableFallback(sequence: seq, payload: payload, at: time, flushIfFull: flushIfFull)
    }

    /// Queues two reliable payloads atomically (e.g. Moonlight `Replug`: unplug +
    /// arrival) in consecutive ENet sequences and in one coalesced datagram whenever
    /// both fit inside `peer.mtu`.
    @discardableResult
    func queueReliablePair(
        first: UnsafeRawBufferPointer,
        second: UnsafeRawBufferPointer,
        flushIfFull: (UnsafeRawBufferPointer) -> Void
    ) -> Bool {
        guard state == .connected else { return false }
        let pairLength = EnetProtocol.sendReliableHeaderLength * 2 + first.count + second.count
        let mtuLimit = min(Int(peer.mtu), EnetReliableSlab.flushBufferBytes)
        if slab.flushLength > EnetReliableSlab.headerLength, slab.flushLength + pairLength > mtuLimit {
            flushPending(send: flushIfFull)
        }
        guard queueReliable(payload: first, flushIfFull: flushIfFull) else { return false }
        return queueReliable(payload: second, flushIfFull: flushIfFull)
    }

    /// Emits the coalesced datagram accumulated in this turn in one transport send.
    func flushPending(send: (UnsafeRawBufferPointer) -> Void) {
        if slab.flushLength > EnetReliableSlab.headerLength {
            send(UnsafeRawBufferPointer(start: slab.flushBuffer, count: slab.flushLength))
            slab.flushLength = 0
        }
        if !slab.pendingFallback.isEmpty {
            for datagram in slab.pendingFallback {
                datagram.withUnsafeBytes { send($0) }
            }
            slab.pendingFallback.removeAll(keepingCapacity: true)
        }
    }

    func hasPendingReliable(channel: UInt8, sequence: UInt16) -> Bool {
        if slab.hasPending(channel: channel, sequence: sequence) {
            return true
        }
        return peer.sentReliable.contains { $0.channel == channel && $0.reliableSequence == sequence }
    }

    /// Securely wipes all cached outbound ciphertext in the retransmit slab and
    /// flush buffer using the caller's barriered zeroer (`dish_secure_zero`).
    func wipeBuffers(_ zero: (UnsafeMutableRawPointer, Int) -> Void) {
        slab.wipe(zero)
        peer.sentReliable.removeAll(keepingCapacity: false)
        peer.heldReliable.removeAll(keepingCapacity: false)
        received.removeAll(keepingCapacity: false)
    }
}

private extension EnetClient {
    func beginFlushHeader(at time: Int64) {
        let assigned = peer.outgoingPeerId < EnetProtocol.maximumPeerId
        var word = peer.outgoingPeerId & EnetProtocol.maximumPeerId
        if assigned {
            word |= (UInt16(peer.outgoingSessionId) << EnetProtocol.headerSessionShift) & EnetProtocol.headerSessionMask
        }
        word |= EnetProtocol.headerFlagSentTime
        let sentTime = UInt16(truncatingIfNeeded: time)
        let buf = UnsafeMutableRawBufferPointer(start: slab.flushBuffer, count: EnetReliableSlab.headerLength)
        buf[0] = UInt8(truncatingIfNeeded: word >> 8)
        buf[1] = UInt8(truncatingIfNeeded: word)
        buf[2] = UInt8(truncatingIfNeeded: sentTime >> 8)
        buf[3] = UInt8(truncatingIfNeeded: sentTime)
        slab.flushLength = EnetReliableSlab.headerLength
        slab.flushTimeMs = time
    }

    func appendCommandToFlush(
        _ commandPtr: UnsafeRawPointer,
        length: Int,
        at time: Int64,
        mtuLimit: Int,
        flushIfFull: (UnsafeRawBufferPointer) -> Void
    ) {
        if slab.flushLength == 0 {
            beginFlushHeader(at: time)
        } else if slab.flushLength + length > mtuLimit, slab.flushLength > EnetReliableSlab.headerLength {
            flushPending(send: flushIfFull)
            beginFlushHeader(at: time)
        }
        if slab.flushLength + length <= EnetReliableSlab.flushBufferBytes {
            slab.flushBuffer.advanced(by: slab.flushLength).copyMemory(from: commandPtr, byteCount: length)
            slab.flushLength += length
        }
    }

    func queueReliableFallback(
        sequence: UInt16,
        payload: UnsafeRawBufferPointer,
        at time: Int64,
        flushIfFull: (UnsafeRawBufferPointer) -> Void
    ) -> Bool {
        slab.fallbackCount += 1
        var writer = ByteWriter(capacity: EnetProtocol.sendReliableHeaderLength + payload.count)
        let reliable = EnetProtocol.commandSendReliable | EnetProtocol.flagAcknowledge
        EnetWire.commandHeader(&writer, command: reliable, channel: EnetProtocol.dataChannel, reliableSequence: sequence)
        writer.u16BE(UInt16(truncatingIfNeeded: payload.count))
        writer.append(Data(payload))
        let datagram = track(channel: EnetProtocol.dataChannel, sequence: sequence, command: writer.data, at: time)
        flushPending(send: flushIfFull)
        slab.pendingFallback.append(datagram)
        return true
    }

    static func writeReliableCommand(
        into base: UnsafeMutableRawPointer,
        sequence: UInt16,
        payload: UnsafeRawBufferPointer
    ) {
        let header = UnsafeMutableRawBufferPointer(start: base, count: EnetProtocol.sendReliableHeaderLength)
        header[0] = EnetProtocol.commandSendReliable | EnetProtocol.flagAcknowledge
        header[1] = EnetProtocol.dataChannel
        header[2] = UInt8(truncatingIfNeeded: sequence >> 8)
        header[3] = UInt8(truncatingIfNeeded: sequence)
        let count = UInt16(truncatingIfNeeded: payload.count)
        header[4] = UInt8(truncatingIfNeeded: count >> 8)
        header[5] = UInt8(truncatingIfNeeded: count)
        if let src = payload.baseAddress, !payload.isEmpty {
            base.advanced(by: EnetProtocol.sendReliableHeaderLength).copyMemory(from: src, byteCount: payload.count)
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The clock side: retransmit what the peer has not acknowledged, give up on
// a peer that has stopped acknowledging, and ping when the link is idle, by
// the fork's own rules (enet_protocol_check_timeouts, send_outgoing_commands).

import Foundation

extension EnetClient {
    /// Advance time: the retransmissions and the ping that are due.
    public func tick() -> [Data] {
        let time = now()
        var out: [Data] = []
        guard tickSlab(at: time, out: &out) else { return out }
        for index in peer.sentReliable.indices {
            guard time - peer.sentReliable[index].sentAtMs >= peer.sentReliable[index].roundTripTimeout else { continue }
            if peer.earliestTimeoutMs == 0 || peer.sentReliable[index].sentAtMs < peer.earliestTimeoutMs {
                peer.earliestTimeoutMs = peer.sentReliable[index].sentAtMs
            }
            if hasTimedOut(peer.sentReliable[index], at: time) {
                let command = peer.sentReliable[index]
                let place = "channel \(command.channel) seq \(command.reliableSequence)"
                let waited = time - peer.earliestTimeoutMs
                giveUp("peer stopped acknowledging: \(place) unacked \(waited) ms over \(command.sendAttempts) sends")
                return out
            }
            out.append(retransmit(at: index, time: time))
        }
        if pingIsDue(at: time) {
            out.append(buildPing(at: time))
        }
        return out
    }

    private func tickSlab(at time: Int64, out: inout [Data]) -> Bool {
        var idx = 0
        while idx < slab.activeCount {
            let slotIndex = slab.activeIndices[idx]
            let entry = slab.entries[slotIndex]
            idx += 1
            guard time - entry.sentAtMs >= entry.roundTripTimeout else { continue }
            if peer.earliestTimeoutMs == 0 || entry.sentAtMs < peer.earliestTimeoutMs {
                peer.earliestTimeoutMs = entry.sentAtMs
            }
            if hasTimedOut(attempts: entry.sendAttempts, at: time) {
                let place = "channel \(entry.channel) seq \(entry.reliableSequence)"
                let waited = time - peer.earliestTimeoutMs
                giveUp("peer stopped acknowledging: \(place) unacked \(waited) ms over \(entry.sendAttempts) sends")
                return false
            }
            out.append(retransmitSlab(slotIndex: slotIndex, time: time))
        }
        return true
    }

    /// Give up after the maximum outright, or after the minimum once the
    /// command has been resent enough times that its doubling window has
    /// passed the limit.
    private func hasTimedOut(_ command: Outgoing, at time: Int64) -> Bool {
        hasTimedOut(attempts: command.sendAttempts, at: time)
    }

    private func hasTimedOut(attempts: Int, at time: Int64) -> Bool {
        let waited = time - peer.earliestTimeoutMs
        if waited >= EnetProtocol.timeoutMaximumMs {
            return true
        }
        let attemptWindow = 1 << min(max(attempts - 1, 0), 30)
        return attemptWindow >= EnetProtocol.timeoutLimit && waited >= EnetProtocol.timeoutMinimumMs
    }

    private func retransmitSlab(slotIndex: Int, time: Int64) -> Data {
        let attempts = slab.entries[slotIndex].sendAttempts
        let scale = attempts < EnetProtocol.timeoutLimit ? max(1, attempts) : EnetProtocol.timeoutLimit
        slab.entries[slotIndex].roundTripTimeout = peerRoundTripTimeout() * Int64(scale)
        slab.entries[slotIndex].sendAttempts = attempts + 1
        slab.entries[slotIndex].sentAtMs = time
        stats.retransmits += 1
        let length = Int(slab.entries[slotIndex].length)
        let bytes = Data(bytes: slab.slotBase(slotIndex), count: length)
        return wrap(bytes, at: time)
    }

    /// Re-wrapped rather than replayed: the header's sent time is what the
    /// peer echoes back to measure the round trip, so a stale one poisons
    /// its estimate. The timeout scales by the attempts before this resend,
    /// as the fork recomputes it before it requeues the command.
    private func retransmit(at index: Int, time: Int64) -> Data {
        let attempts = peer.sentReliable[index].sendAttempts
        let scale = attempts < EnetProtocol.timeoutLimit ? max(1, attempts) : EnetProtocol.timeoutLimit
        peer.sentReliable[index].roundTripTimeout = peerRoundTripTimeout() * Int64(scale)
        peer.sentReliable[index].sendAttempts = attempts + 1
        peer.sentReliable[index].sentAtMs = time
        stats.retransmits += 1
        return wrap(peer.sentReliable[index].command, at: time)
    }

    /// Only while connected, with nothing reliable outstanding, once half a
    /// second has passed since the peer last acknowledged anything: a peer
    /// that is answering needs no keepalive, and one that owes an
    /// acknowledgement is already on the retransmit clock.
    private func pingIsDue(at time: Int64) -> Bool {
        let idle = slab.activeCount == 0 && peer.sentReliable.isEmpty
        return state == .connected && idle && time - peer.lastReceiveMs >= EnetProtocol.pingIntervalMs
    }

    private func buildPing(at time: Int64) -> Data {
        peer.systemReliableSequence &+= 1
        var writer = ByteWriter(capacity: EnetProtocol.pingLength)
        let ping = EnetProtocol.commandPing | EnetProtocol.flagAcknowledge
        EnetWire.commandHeader(&writer, command: ping, channel: EnetProtocol.systemChannel, reliableSequence: peer.systemReliableSequence)
        return track(channel: EnetProtocol.systemChannel, sequence: peer.systemReliableSequence, command: writer.data, at: time)
    }

    /// The peer's retransmission timeout: the estimate plus the lesser of
    /// itself and four times the variance, capped at a fifth of the maximum.
    func peerRoundTripTimeout() -> Int64 {
        let variance = 4 * max(1, peer.roundTripTimeVariance)
        let timeout = peer.roundTripTime + min(peer.roundTripTime, variance)
        return min(max(timeout, 1), EnetProtocol.timeoutMaximumMs / 5)
    }
}

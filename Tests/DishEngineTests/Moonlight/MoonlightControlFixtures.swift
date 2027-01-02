// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Foundation
@testable import DishCore
@testable import DishEngine

/// Records what a control session sends; the test hands it the host's datagrams.
final class FakeControlTransport: MoonlightControlTransport, @unchecked Sendable {
    private var handler: (@Sendable (Data) -> Void)?
    private let lock = NSLock()
    private var sent: [Data] = []
    private var closedValue = false

    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void) {
        lock.lock()
        handler = handle
        lock.unlock()
    }

    func deliver(_ datagram: Data) {
        lock.lock()
        let callback = handler
        lock.unlock()
        callback?(datagram)
    }

    var closed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedValue
    }

    func send(_ datagram: Data) {
        lock.lock()
        sent.append(datagram)
        lock.unlock()
    }

    func send(_ bytes: UnsafeRawBufferPointer) {
        send(Data(bytes))
    }

    func close() {
        lock.lock()
        closedValue = true
        lock.unlock()
    }

    func takeSent() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        let out = sent
        sent = []
        return out
    }
}

/// The host's side of the control stream, for a test that plays the host
/// to a session sealing under `rikey`.
protocol PlaysMoonlightHost {
    var rikey: Data { get }
}

extension PlaysMoonlightHost {
    /// What the host answers a CONNECT with: peer 0x42 under session 2.
    func verifyConnect(connectId: UInt32 = 7) -> Data {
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

    /// A reliable command from the host carrying one sealed control packet.
    func hostPacket(seq: UInt16, plaintext: Data, hostSeq: UInt32) -> Data {
        let packet = MoonlightControlPacket.seal(key: SymmetricKey(data: rikey), seq: hostSeq, plaintext: plaintext) ?? Data()
        var writer = ByteWriter(capacity: 64)
        writer.u16BE(0xA000)
        writer.u16BE(0x2222)
        EnetWire.commandHeader(
            &writer,
            command: EnetProtocol.commandSendReliable | EnetProtocol.flagAcknowledge,
            channel: 0,
            reliableSequence: seq
        )
        writer.u16BE(UInt16(packet.count))
        writer.append(packet)
        return writer.data
    }

    /// The plaintext the session sealed into one sent ENet datagram (first reliable command).
    func plaintext(of datagram: Data) -> Data? {
        reliableCommands(in: [datagram]).first?.plaintext
    }

    /// Walks every ENet `SEND_RELIABLE` command inside a sequence of (possibly
    /// coalesced) UDP datagrams, opening each sealed control packet under `rikey`.
    func reliableCommands(in datagrams: [Data]) -> [DecodedEnetReliable] {
        let key = SymmetricKey(data: rikey)
        var out: [DecodedEnetReliable] = []
        for datagram in datagrams {
            var reader = ByteReader(datagram)
            guard EnetWire.readDatagramHeader(&reader) != nil else { continue }
            while reader.remaining >= EnetProtocol.commandHeaderLength, let cmd = EnetWire.readCommandHeader(&reader) {
                guard let size = EnetProtocol.size(ofCommand: cmd.number),
                      let body = reader.take(size - EnetProtocol.commandHeaderLength) else { break }
                if let offset = EnetProtocol.dataLengthOffset(ofCommand: cmd.number) {
                    var bodyReader = ByteReader(body)
                    guard bodyReader.skip(offset - EnetProtocol.commandHeaderLength),
                          let length = bodyReader.u16BE(),
                          let payload = reader.take(Int(length)) else { break }
                    if cmd.number == EnetProtocol.commandSendReliable {
                        var pktReader = ByteReader(payload)
                        let packetType = pktReader.u16LE() ?? 0
                        _ = pktReader.u16LE()
                        let controlSeq = pktReader.u32LE() ?? 0
                        let plain: Data? = if case let .plaintext(opened) = MoonlightControlPacket.open(key: key, packet: payload) {
                            opened
                        } else {
                            nil
                        }
                        out.append(DecodedEnetReliable(
                            commandByte: cmd.command,
                            channel: cmd.channel,
                            reliableSequence: cmd.reliableSequence,
                            packetType: packetType,
                            controlSeq: controlSeq,
                            plaintext: plain
                        ))
                    }
                }
            }
        }
        return out
    }
}

struct DecodedEnetReliable {
    let commandByte: UInt8
    let channel: UInt8
    let reliableSequence: UInt16
    let packetType: UInt16
    let controlSeq: UInt32
    let plaintext: Data?
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Byte-for-byte verification of DishCore's protocol-6 media-lane primitives
// against the cross-repo reference fixture `Fixtures/screen-v1.json`
// (satellite/tests/fixtures/screen-vectors/screen-v1.json).

import CryptoKit
import DishCore
import Foundation
import XCTest

private struct ScreenVectorFile: Decodable {
    let format: Int
    let keys: ScreenKeysVector
    let datagrams: [ScreenDatagramVector]
    let plans: [ScreenPlanVector]
    let parity: [ScreenParityVector]
    let rebuilds: [ScreenRebuildVector]
    let flights: [ScreenFlightVector]
    let repairs: [ScreenRepairVector]
}

private struct ScreenKeysVector: Decodable {
    let pairingKey: String
    let streamSalt: String
    let viewerSalt: String
    let viewerTag: String
    let streamId: UInt32
    let up: String
    let down: String
}

private struct ScreenDatagramVector: Decodable {
    let name: String
    let aead: String
    let direction: String
    let packetNumber: UInt64
    let inner: String
    let datagram: String
}

private struct ScreenPlanVector: Decodable {
    let frameBytes: Int
    let shardLimit: Int
    let dataShards: Int
    let shardSize: Int
    let blocks: Int
    let blockData: [Int]
}

private struct ScreenParityRowVector: Decodable {
    let row: Int
    let parity: String
}

private struct ScreenParityVector: Decodable {
    let blockDataShards: Int
    let shardSize: Int
    let data: [String]
    let rows: [ScreenParityRowVector]
}

private struct ScreenRebuildVector: Decodable {
    let blockDataShards: Int
    let shardSize: Int
    let seed: Int
    let lostPositions: [Int]
    let parity: [ScreenParityRowVector]
    let dataSha256: String
}

private struct ScreenFlightVector: Decodable {
    let name: String
    let aead: String
    let frameBytes: Int
    let seed: Int
    let shardLimit: Int
    let parityShards: Int
    let flags: UInt8
    let frame: UInt32
    let refFrame: UInt32
    let firstPacketNumber: UInt64
    let sendTimeUsBase: UInt32
    let sendTimeUsStep: UInt32
    let captureAgeUs: UInt32
    let dataShards: Int
    let shardSize: Int
    let blocks: Int
    let blockData: [Int]
    let shardsSha256: String
    let datagramsSha256: String
    let firstDatagram: String
    let lastDatagram: String
}

private struct ScreenRepairShardVector: Decodable {
    let shard: Int
    let block: Int
    let row: Int
    let datagram: String
}

private struct ScreenRepairVector: Decodable {
    let name: String
    let flight: String
    let aead: String
    let reportPacketNumber: UInt64
    let report: String
    let reportDatagram: String
    let flags: UInt8
    let firstPacketNumber: UInt64
    let sendTimeUsBase: UInt32
    let sendTimeUsStep: UInt32
    let captureAgeUs: UInt32
    let shards: [ScreenRepairShardVector]
}

final class ScreenMediaVectorTests: XCTestCase {

    private func loadVectors() throws -> ScreenVectorFile {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("screen-v1.json")
        return try JSONDecoder().decode(ScreenVectorFile.self, from: Data(contentsOf: fixture))
    }

    private func pattern(_ length: Int, seed: Int) -> Data {
        Data((0 ..< length).map { idx in UInt8((idx * 131 + (idx >> 8) * 17 + seed) & 0xFF) })
    }

    private func sha256Hex(_ data: Data) -> String {
        hexString(Data(SHA256.hash(data: data)))
    }

    // MARK: - Keys & ViewerTag

    func testKeysAndViewerTagMatchScreenV1Vectors() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.format, 1)
        let pairingKey = hexData(vectors.keys.pairingKey)
        let streamSalt = hexData(vectors.keys.streamSalt)
        let viewerSalt = hexData(vectors.keys.viewerSalt)
        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: vectors.keys.streamId,
            direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: vectors.keys.streamId,
            direction: .down
        )
        XCTAssertEqual(hexString(keyBytes(upKey)), vectors.keys.up)
        XCTAssertEqual(hexString(keyBytes(downKey)), vectors.keys.down)
        XCTAssertEqual(MediaCrypto.viewerTagHex(viewerSalt: viewerSalt), vectors.keys.viewerTag)
        XCTAssertEqual(MediaCrypto.preferredAeads(hardwareAesAvailable: true), [.aes256gcm, .chacha20poly1305])
        XCTAssertEqual(MediaCrypto.preferredAeads(hardwareAesAvailable: false), [.chacha20poly1305])
    }

    // MARK: - Sealed Datagrams & Inner Message Round-Trips

    func testAllDatagramVectorsSealOpenAndRoundTripWireMessages() throws {
        let vectors = try loadVectors()
        let upKey = SymmetricKey(data: hexData(vectors.keys.up))
        let downKey = SymmetricKey(data: hexData(vectors.keys.down))
        let streamId = vectors.keys.streamId

        for entry in vectors.datagrams {
            let aead = try XCTUnwrap(MediaAead(rawValue: entry.aead), entry.name)
            let key = entry.direction == "up" ? upKey : downKey
            let inner = hexData(entry.inner)
            let expectedDatagram = hexData(entry.datagram)

            let sealed = try MediaCrypto.sealDatagram(
                aead: aead,
                key: key,
                streamId: streamId,
                packetNumber: entry.packetNumber,
                inner: inner
            )
            XCTAssertEqual(sealed, expectedDatagram, "seal mismatch for \(entry.name) (\(entry.aead))")
            let opened = try MediaCrypto.openDatagram(expectedDatagram, aead: aead, key: key, expectedStreamId: streamId)
            XCTAssertEqual(opened.header.packetNumber, entry.packetNumber)
            XCTAssertEqual(opened.inner, inner, "open mismatch for \(entry.name) (\(entry.aead))")
            try assertInnerCodecMatches(name: entry.name, inner: inner, datagramBytes: expectedDatagram.count)
        }
    }

    private func assertInnerCodecMatches(name: String, inner: Data, datagramBytes: Int) throws {
        if name.hasPrefix("report") {
            let parsed = try XCTUnwrap(ScreenWire.decodeReport(inner), name)
            XCTAssertEqual(ScreenWire.encodeReport(parsed), inner, name)
            return
        }
        if name == "ping" {
            XCTAssertEqual(inner, ScreenWire.encodePing(ScreenPingPacket(seq: 1, clientTimeUs: 0x0000_0001_0203_0405)))
            return
        }
        if name.hasPrefix("probe-ack") {
            let small = name == "probe-ack-small"
            let ack = ScreenProbeAckPacket(
                probeId: small ? 0 : 7,
                datagramBytes: small ? 40 : 1472,
                token: small ? Data(0xD0 ... 0xD7) : Data(0xE0 ... 0xE7)
            )
            XCTAssertEqual(inner, ScreenWire.encodeProbeAck(ack))
            return
        }
        let decoded = try XCTUnwrap(ScreenWire.decodeInbound(inner, datagramBytes: datagramBytes), name)
        switch decoded {
        case let .pong(pong): XCTAssertEqual(ScreenWire.encodePong(pong), inner)
        case let .probe(probe):
            XCTAssertEqual(ScreenWire.encodeProbe(probeId: probe.probeId, token: probe.token, datagramBytes: datagramBytes), inner)
        case let .idle(idle): XCTAssertEqual(ScreenWire.encodeIdle(idle), inner)
        case let .end(end):
            XCTAssertEqual(ScreenWire.encodeEnd(reason: end.rawReason), inner)
            XCTAssertEqual(end.reason, .appExited)
        case let .audio(audio): XCTAssertEqual(ScreenWire.encodeAudio(audio), inner)
        case .video, .cursor: XCTFail("unexpected video or cursor in datagrams list")
        }
    }

    // MARK: - Shard Plans, Parity & Rebuilds

    func testAllShardPlanVectorsMatch() throws {
        for entry in try loadVectors().plans {
            let plan = try XCTUnwrap(ShardPlan(frameBytes: entry.frameBytes, shardLimit: entry.shardLimit))
            XCTAssertEqual(plan.dataShards, entry.dataShards)
            XCTAssertEqual(plan.shardSize, entry.shardSize)
            XCTAssertEqual(plan.blocks, entry.blocks)
            XCTAssertEqual(plan.blockData, entry.blockData)
        }
    }

    func testAllParityVectorsMatch() throws {
        for entry in try loadVectors().parity {
            let dataShards = entry.data.map { [UInt8](hexData($0)) }
            for rowEntry in entry.rows {
                let computed = try XCTUnwrap(ShardRebuild.parityRow(dataShards: dataShards, shardSize: entry.shardSize, row: rowEntry.row))
                XCTAssertEqual(hexString(Data(computed)), rowEntry.parity)
            }
        }
    }

    func testAllRebuildVectorsMatch() throws {
        for entry in try loadVectors().rebuilds {
            let lost = Set(entry.lostPositions)
            var dataHave: [Int: [UInt8]] = [:]
            for position in 0 ..< entry.blockDataShards where !lost.contains(position) {
                dataHave[position] = [UInt8](pattern(entry.shardSize, seed: entry.seed + position))
            }
            let parityHave = Dictionary(uniqueKeysWithValues: entry.parity.map { ($0.row, [UInt8](hexData($0.parity))) })
            let rebuilt = try XCTUnwrap(ShardRebuild.rebuildBlock(
                blockSize: entry.blockDataShards,
                shardSize: entry.shardSize,
                dataHave: dataHave,
                parityHave: parityHave
            ))
            let joined = rebuilt.reduce(into: Data()) { $0.append(contentsOf: $1) }
            XCTAssertEqual(sha256Hex(joined), entry.dataSha256)
        }
    }

    // MARK: - Whole Flights & Repairs

    func testAllFlightVectorsMatchByteForByte() throws {
        let vectors = try loadVectors()
        let downKey = SymmetricKey(data: hexData(vectors.keys.down))
        for entry in vectors.flights {
            try verifyFlight(entry, downKey: downKey, streamId: vectors.keys.streamId)
        }
    }

    private struct VideoSealContext {
        let aead: MediaAead
        let key: SymmetricKey
        let streamId: UInt32
        let flags: UInt8
        let flight: ScreenFlightVector
        let dataShards: Int
        let captureAgeUs: UInt32
    }

    private func verifyFlight(_ entry: ScreenFlightVector, downKey: SymmetricKey, streamId: UInt32) throws {
        let aead = try XCTUnwrap(MediaAead(rawValue: entry.aead))
        let frameData = pattern(entry.frameBytes, seed: entry.seed)
        let built = try XCTUnwrap(ShardRebuild.flightShards(
            frame: frameData,
            shardLimit: entry.shardLimit,
            parityShards: entry.parityShards
        ))
        XCTAssertEqual(built.plan.blockData, entry.blockData, entry.name)
        let ctx = VideoSealContext(
            aead: aead,
            key: downKey,
            streamId: streamId,
            flags: entry.flags,
            flight: entry,
            dataShards: built.plan.dataShards,
            captureAgeUs: entry.captureAgeUs
        )
        var allShards = Data()
        var allDatagrams = Data()
        var first = Data()
        var last = Data()
        for (index, shard) in built.shards.enumerated() {
            allShards.append(shard)
            let sendTime = entry.sendTimeUsBase &+ UInt32(index) &* entry.sendTimeUsStep
            let datagram = try sealVideoShard(
                ctx: ctx,
                packetNumber: entry.firstPacketNumber &+ UInt64(index),
                shardIndex: index,
                sendTimeUs: sendTime,
                payload: shard
            )
            allDatagrams.append(datagram)
            if index == 0 {
                first = datagram
            }
            if index == built.shards.count - 1 {
                last = datagram
            }
        }
        XCTAssertEqual(sha256Hex(allShards), entry.shardsSha256, entry.name)
        XCTAssertEqual(sha256Hex(allDatagrams), entry.datagramsSha256, entry.name)
        XCTAssertEqual(hexString(first), entry.firstDatagram, entry.name)
        XCTAssertEqual(hexString(last), entry.lastDatagram, entry.name)
    }

    func testAllRepairVectorsMatchByteForByte() throws {
        let vectors = try loadVectors()
        let upKey = SymmetricKey(data: hexData(vectors.keys.up))
        let downKey = SymmetricKey(data: hexData(vectors.keys.down))
        for entry in vectors.repairs {
            let flight = try XCTUnwrap(vectors.flights.first { $0.name == entry.flight }, entry.name)
            try verifyRepair(entry, flight: flight, upKey: upKey, downKey: downKey, streamId: vectors.keys.streamId)
        }
    }

    private func verifyRepair(
        _ entry: ScreenRepairVector,
        flight: ScreenFlightVector,
        upKey: SymmetricKey,
        downKey: SymmetricKey,
        streamId: UInt32
    ) throws {
        let aead = try XCTUnwrap(MediaAead(rawValue: entry.aead))
        let reportBytes = hexData(entry.report)
        let decodedReport = try XCTUnwrap(ScreenWire.decodeReport(reportBytes), entry.name)
        XCTAssertEqual(ScreenWire.encodeReport(decodedReport), reportBytes, entry.name)
        let sealedReport = try MediaCrypto.sealDatagram(
            aead: aead,
            key: upKey,
            streamId: streamId,
            packetNumber: entry.reportPacketNumber,
            inner: reportBytes
        )
        XCTAssertEqual(hexString(sealedReport), entry.reportDatagram, entry.name)
        let plan = try XCTUnwrap(ShardPlan(frameBytes: flight.frameBytes, shardLimit: flight.shardLimit))
        let repairs = ShardRebuild.repairShards(
            frame: pattern(flight.frameBytes, seed: flight.seed),
            plan: plan,
            parityShards: flight.parityShards,
            needed: decodedReport.needed.map(Int.init)
        )
        let ctx = VideoSealContext(
            aead: aead,
            key: downKey,
            streamId: streamId,
            flags: entry.flags,
            flight: flight,
            dataShards: plan.dataShards,
            captureAgeUs: entry.captureAgeUs
        )
        XCTAssertEqual(repairs.count, entry.shards.count, entry.name)
        for (index, (built, expected)) in zip(repairs, entry.shards).enumerated() {
            XCTAssertEqual(built.shard, expected.shard, entry.name)
            let datagram = try sealVideoShard(
                ctx: ctx,
                packetNumber: entry.firstPacketNumber &+ UInt64(index),
                shardIndex: built.shard,
                sendTimeUs: entry.sendTimeUsBase &+ UInt32(index) &* entry.sendTimeUsStep,
                payload: built.bytes
            )
            XCTAssertEqual(hexString(datagram), expected.datagram, "\(entry.name) shard \(index)")
        }
    }

    private func sealVideoShard(
        ctx: VideoSealContext,
        packetNumber: UInt64,
        shardIndex: Int,
        sendTimeUs: UInt32,
        payload: Data
    ) throws -> Data {
        let video = ScreenVideoPacket(
            flags: ScreenVideoFlags(rawValue: ctx.flags),
            frame: ctx.flight.frame,
            refFrame: ctx.flight.refFrame,
            frameBytes: UInt32(ctx.flight.frameBytes),
            dataShards: UInt16(ctx.dataShards),
            parityShards: UInt16(ctx.flight.parityShards),
            shard: UInt16(shardIndex),
            sendTimeUs: sendTimeUs,
            captureAgeUs: ctx.captureAgeUs,
            payload: payload
        )
        return try MediaCrypto.sealDatagram(
            aead: ctx.aead,
            key: ctx.key,
            streamId: ctx.streamId,
            packetNumber: packetNumber,
            inner: ScreenWire.encodeVideo(video)
        )
    }
}

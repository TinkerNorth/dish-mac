// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Unit tests for D-95 additive Protocol 6 wire fields (`capture10us`,
// `encode10us`, `0x04 HDR10`, `0x07 CURSOR`), `FrameStore` propagation,
// `ScreenStreamOffer` / `ScreenStreamTelemetryDto` decoding, and
// `ScreenTelemetrySnapshot` helpers.

import DishCore
import Foundation
import XCTest

final class ScreenTelemetryAndWireTests: XCTestCase {

    func testVideoHeaderCapture10usEncode10usAndHdr10FlagRoundTripAndExactOffsets() throws {
        let packet = ScreenVideoPacket(
            flags: [.keyframe, .hdr10],
            capture10us: 0x0123,
            frame: 42,
            refFrame: 0,
            frameBytes: 1200,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            encode10us: 0xABCD,
            sendTimeUs: 987_654,
            captureAgeUs: 1950,
            payload: Data([0xDE, 0xAD, 0xBE, 0xEF])
        )
        let encoded = ScreenWire.encodeVideo(packet)
        XCTAssertEqual(encoded.count, ScreenMediaConstants.videoHeaderBytes + 4)
        XCTAssertEqual(encoded[0], ScreenMessageKind.video.rawValue)
        XCTAssertEqual(encoded[1], 0x05, "KEYFRAME (0x01) | HDR10 (0x04)")
        XCTAssertEqual(encoded[2], 0x01, "capture10us MSB at byte 2 (u16 BE)")
        XCTAssertEqual(encoded[3], 0x23, "capture10us LSB at byte 3 (u16 BE)")
        XCTAssertEqual(encoded[22], 0xAB, "encode10us MSB at byte 22 (u16 BE)")
        XCTAssertEqual(encoded[23], 0xCD, "encode10us LSB at byte 23 (u16 BE)")

        let decoded = try XCTUnwrap(ScreenWire.decodeVideo(encoded))
        XCTAssertEqual(decoded, packet)
    }

    func testLegacyVideoHeaderDefaultsZeroInReservedOffsetsAndClearsHdr10() throws {
        let legacy = ScreenVideoPacket(
            flags: .keyframe,
            frame: 1,
            refFrame: 0,
            frameBytes: 4,
            dataShards: 1,
            parityShards: 0,
            shard: 0,
            sendTimeUs: 100,
            captureAgeUs: 50,
            payload: Data([1, 2, 3, 4])
        )
        let encoded = ScreenWire.encodeVideo(legacy)
        XCTAssertEqual([encoded[1], encoded[2], encoded[3], encoded[22], encoded[23]], [0x01, 0, 0, 0, 0])
        let decoded = try XCTUnwrap(ScreenWire.decodeVideo(encoded))
        XCTAssertEqual(decoded.capture10us, 0)
        XCTAssertEqual(decoded.encode10us, 0)
        XCTAssertFalse(decoded.flags.contains(.hdr10))
    }

    func testVideoHeaderSaturation65535RoundTrips() throws {
        let saturated = ScreenVideoPacket(
            flags: [.repair, .hdr10],
            capture10us: UInt16.max,
            frame: 7,
            refFrame: 6,
            frameBytes: 2,
            dataShards: 1,
            parityShards: 1,
            shard: 0,
            encode10us: UInt16.max,
            sendTimeUs: 200,
            captureAgeUs: 700_000,
            payload: Data([0xAA, 0xBB])
        )
        let decoded = try XCTUnwrap(ScreenWire.decodeVideo(ScreenWire.encodeVideo(saturated)))
        XCTAssertEqual(decoded.capture10us, 65535)
        XCTAssertEqual(decoded.encode10us, 65535)
    }

    func testCursorMessageRoundTripWithAndWithoutShapeChunk() {
        let moveOnly = ScreenCursorPacket(flags: .visible, shapeGen: 9, x: -120, y: 480, hotspotX: 4, hotspotY: 6)
        let moveBytes = ScreenWire.encodeCursor(moveOnly)
        XCTAssertEqual(moveBytes.count, ScreenMediaConstants.cursorHeaderBytes)
        XCTAssertEqual(ScreenWire.decodeInbound(moveBytes, datagramBytes: moveBytes.count), .cursor(moveOnly))

        let withShape = ScreenCursorPacket(
            flags: [.visible, .hasShape],
            shapeGen: 10,
            x: 1280,
            y: 720,
            hotspotX: 1,
            hotspotY: 2,
            shape: ScreenCursorShapeChunk(width: 32, height: 32, chunkIndex: 0, chunkTotal: 2, bytes: Data([0x11, 0x22, 0x33, 0x44]))
        )
        let shapeBytes = ScreenWire.encodeCursor(withShape)
        XCTAssertEqual(ScreenWire.decodeInbound(shapeBytes, datagramBytes: shapeBytes.count), .cursor(withShape))

        var truncatedShape = moveBytes
        truncatedShape[1] = ScreenCursorFlags([.visible, .hasShape]).rawValue
        XCTAssertNil(ScreenWire.decodeCursor(truncatedShape), "hasShape without 6-byte shape header must fail")
    }

    func testFrameStorePropagatesHdr10AndHostTimingsAcrossShardsAndRejectsConflictingHdr10() throws {
        var store = FrameStore()
        let payload = Data((0 ..< 2500).map { UInt8($0 & 0xFF) })
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: payload, shardLimit: 1140, parityShards: 1))
        XCTAssertEqual(flight.plan.dataShards, 3)

        let shard0 = makeShardPacket(shard: 0, payload: flight.shards[0], frameBytes: payload.count, flags: [.keyframe, .hdr10])
        XCTAssertTrue(store.ingestVideo(shard0, arrivalUs: 10000).readyFrames.isEmpty)

        // Conflicting HDR10 flag on the same frame must be rejected cleanly.
        let conflicting = makeShardPacket(
            shard: 1,
            payload: flight.shards[1],
            frameBytes: payload.count,
            flags: [.keyframe],
            capture10us: 62,
            encode10us: 115
        )
        XCTAssertTrue(store.ingestVideo(conflicting, arrivalUs: 10010).readyFrames.isEmpty)

        let shard1 = makeShardPacket(
            shard: 1,
            payload: flight.shards[1],
            frameBytes: payload.count,
            flags: [.keyframe, .hdr10],
            capture10us: 62,
            encode10us: 115
        )
        XCTAssertTrue(store.ingestVideo(shard1, arrivalUs: 10020).readyFrames.isEmpty)

        let shard2 = makeShardPacket(
            shard: 2,
            payload: flight.shards[2],
            frameBytes: payload.count,
            flags: [.keyframe, .hdr10],
            capture10us: 62,
            encode10us: 115
        )
        let ready = try XCTUnwrap(store.ingestVideo(shard2, arrivalUs: 10030).readyFrames.first)
        XCTAssertEqual(ready.data, payload)
        XCTAssertTrue(ready.isHdr10)
        XCTAssertEqual(ready.capture10us, 62)
        XCTAssertEqual(ready.encode10us, 115)
    }

    func testScreenStreamOfferDecodesFullD95AndLegacyPayloads() throws {
        let full = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(ScreenTelemetryFixtures.fullD95StateJSON.utf8))
        let stream = try XCTUnwrap(full.stream)
        let video = try XCTUnwrap(stream.video)
        XCTAssertTrue(video.isHdr10)
        XCTAssertEqual(video.hdr, .hdr10)
        XCTAssertEqual(video.bitDepth, 10)
        XCTAssertEqual(video.colorSpace, .bt2020pq)
        XCTAssertEqual(video.displayMode, .virtualDriverEncode)
        XCTAssertEqual(video.virtualRefreshHz, 240)
        XCTAssertEqual(video.cursorChannel, true)
        XCTAssertEqual(stream.audio?.soundStrategy, .virtualSink)
        let telemetry = try XCTUnwrap(stream.telemetry)
        XCTAssertEqual(telemetry.captureUs, 620)
        XCTAssertEqual(telemetry.encodeUs, 1150)
        XCTAssertEqual(telemetry.hostQueueUs, 180)
        XCTAssertEqual(telemetry.encoderName, "NVIDIA GeForce RTX 4090 (NVENC)")
        XCTAssertFalse(telemetry.softwareEncoder)

        let legacy = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(ScreenTelemetryFixtures.legacyStateJSON.utf8))
        XCTAssertEqual(legacy.stream?.video?.isHdr10, false)
        XCTAssertNil(legacy.stream?.video?.displayMode)
        XCTAssertNil(legacy.stream?.audio?.soundStrategy)
        XCTAssertNil(legacy.stream?.telemetry)
    }

    func testScreenViewerDescriptorEncodesHdr10AndOmitsNilMaxLuminance() throws {
        let hdrDescriptor = ScreenViewerDescriptor(
            port: 50734,
            salt: "00112233445566778899aabbccddeeff",
            video: [
                ScreenViewerVideoCap(codec: .hevc, maxWidth: 3840, maxHeight: 2160, maxFps: 120, hdr10: true),
                ScreenViewerVideoCap(codec: .h264, maxWidth: 1920, maxHeight: 1080, maxFps: 60, hdr10: false)
            ],
            display: ScreenViewerDisplay(width: 2560, height: 1440, refreshHz: 120, hdr10: true, maxLuminanceNits: 1000),
            aead: [.aes256gcm],
            link: .ethernet,
            cursor: false
        )
        let hdrJson = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(hdrDescriptor)) as? [String: Any])
        XCTAssertEqual(hdrJson["liveCodecSwitch"] as? Bool, true)
        let videoArr = try XCTUnwrap(hdrJson["video"] as? [[String: Any]])
        XCTAssertEqual(videoArr[0]["hdr10"] as? Bool, true)
        XCTAssertEqual(videoArr[1]["hdr10"] as? Bool, false)
        let displayObj = try XCTUnwrap(hdrJson["display"] as? [String: Any])
        XCTAssertEqual(displayObj["hdr10"] as? Bool, true)
        XCTAssertEqual(displayObj["maxLuminanceNits"] as? Int, 1000)

        let noLiveSwitch = ScreenViewerDescriptor(
            port: 50734,
            salt: "00112233445566778899aabbccddeeff",
            video: [],
            display: ScreenViewerDisplay(width: 1920, height: 1080, refreshHz: 60),
            aead: [.aes256gcm],
            liveCodecSwitch: false
        )
        let noSwitchJson = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(noLiveSwitch)) as? [String: Any])
        XCTAssertEqual(noSwitchJson["liveCodecSwitch"] as? Bool, false)

        let sdrDisplay = ScreenViewerDisplay(width: 1920, height: 1080, refreshHz: 60, hdr10: false, maxLuminanceNits: nil)
        let sdrObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sdrDisplay)) as? [String: Any])
        XCTAssertEqual(sdrObj["hdr10"] as? Bool, false)
        XCTAssertNil(sdrObj["maxLuminanceNits"])
    }

    func testScreenTelemetrySnapshotConvenienceMetrics() {
        let empty = ScreenTelemetrySnapshot()
        XCTAssertFalse(empty.hdrActive)
        XCTAssertNil(empty.rttMs)
        XCTAssertNil(empty.jitterMs)
        XCTAssertNil(empty.lossPct)
        XCTAssertEqual(empty.bitrateKbps, 0)

        let live = ScreenTelemetrySnapshot(
            captureUs: 620,
            encodeUs: 1150,
            hostQueueUs: 180,
            networkRttUs: 2500,
            clientDecodeUs: 1800,
            clientPipelineUs: 2200,
            fps: 120,
            bitrateBps: 42_500_000,
            lossPerMillion: 2500,
            codec: .hevc,
            hdr: .hdr10,
            displayMode: .virtualDriverEncode,
            strategyActive: .virtualDriverEncode,
            soundStrategyActive: .virtualSink,
            renderUs: 350,
            jitterUs: 400
        )
        XCTAssertTrue(live.hdrActive)
        XCTAssertEqual(live.rttMs, 2.5)
        XCTAssertEqual(live.jitterMs, 0.4)
        XCTAssertEqual(live.lossPct, 0.25)
        XCTAssertEqual(live.bitrateKbps, 42500)
    }

    private func makeShardPacket(
        shard: UInt16,
        payload: Data,
        frameBytes: Int,
        flags: ScreenVideoFlags,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0
    ) -> ScreenVideoPacket {
        ScreenVideoPacket(
            flags: flags,
            capture10us: capture10us,
            frame: 1,
            refFrame: 0,
            frameBytes: UInt32(frameBytes),
            dataShards: 3,
            parityShards: 1,
            shard: shard,
            encode10us: encode10us,
            sendTimeUs: 5000 + UInt32(shard) * 10,
            captureAgeUs: 1950,
            payload: payload
        )
    }
}

final class FrameStorePoolTests: XCTestCase {
    func testFrameStoreRecyclesPooledPartialsWithoutLeakingHdr10OrStageTimings() throws {
        var store = FrameStore()

        let frame1Data = Data((0 ..< 2500).map { UInt8($0 & 0xFF) })
        let f1 = try XCTUnwrap(feedFrameFlight(
            into: &store,
            frame: 1,
            refFrame: 0,
            payload: frame1Data,
            flags: [.keyframe, .hdr10],
            capture10us: 90,
            encode10us: 140
        ))
        XCTAssertEqual(f1.data, frame1Data)
        XCTAssertTrue(f1.isHdr10)
        XCTAssertEqual(f1.capture10us, 90)
        XCTAssertEqual(f1.encode10us, 140)

        let frame2Data = Data((0 ..< 1800).map { UInt8(($0 * 7) & 0xFF) })
        let f2 = try XCTUnwrap(feedFrameFlight(
            into: &store,
            frame: 2,
            refFrame: 1,
            payload: frame2Data,
            flags: []
        ))
        XCTAssertEqual(f2.data, frame2Data)
        XCTAssertFalse(f2.isHdr10)
        XCTAssertEqual(f2.capture10us, 0)
        XCTAssertEqual(f2.encode10us, 0)

        let frame3Data = Data((0 ..< 2300).map { UInt8(($0 * 13) & 0xFF) })
        let f3 = try XCTUnwrap(feedFrameFlight(
            into: &store,
            frame: 3,
            refFrame: 2,
            payload: frame3Data,
            flags: [.hdr10],
            dropFirstShard: true,
            capture10us: 45,
            encode10us: 80
        ))
        XCTAssertEqual(f3.data, frame3Data)
        XCTAssertTrue(f3.isHdr10)
        XCTAssertEqual(f3.capture10us, 45)
        XCTAssertEqual(f3.encode10us, 80)
    }

    private func feedFrameFlight(
        into store: inout FrameStore,
        frame: UInt32,
        refFrame: UInt32,
        payload: Data,
        flags: ScreenVideoFlags,
        dropFirstShard: Bool = false,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0
    ) throws -> ReadyVideoFrame? {
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: payload, shardLimit: 1000, parityShards: 1))
        let startIdx = dropFirstShard ? 1 : 0
        let endIdx = dropFirstShard ? flight.shards.count : flight.plan.dataShards
        var ready: ReadyVideoFrame?
        for idx in startIdx ..< endIdx {
            let carryTimings = idx == endIdx - 1
            let step = store.ingestVideo(
                ScreenVideoPacket(
                    flags: flags,
                    capture10us: carryTimings ? capture10us : 0,
                    frame: frame,
                    refFrame: refFrame,
                    frameBytes: UInt32(payload.count),
                    dataShards: UInt16(flight.plan.dataShards),
                    parityShards: 1,
                    shard: UInt16(idx),
                    encode10us: carryTimings ? encode10us : 0,
                    sendTimeUs: frame * 1000,
                    captureAgeUs: 400,
                    payload: flight.shards[idx]
                ),
                arrivalUs: UInt64(frame) * 1000 + UInt64(idx)
            )
            ready = step.readyFrames.first ?? ready
        }
        return ready
    }
}

private enum ScreenTelemetryFixtures {
    static let fullD95StateJSON = """
    {
      "epoch": 41,
      "apps": [{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
      "app": {"id":"desktop","state":"running"},
      "video": {"on":"self"},
      "audio": {"on":"self","route":"picture"},
      "stream": {
        "id": 2915131307,
        "port": 9880,
        "salt": "00112233445566778899aabbccddeeff",
        "viewerTag": "1e79070dc43a730d",
        "aead": "aes256gcm",
        "video": {
          "codec": "hevc",
          "width": 2560,
          "height": 1440,
          "fps": 120,
          "hdr": "hdr10",
          "bitDepth": 10,
          "colorSpace": "bt2020pq",
          "displayMode": "virtual_driver_encode",
          "virtualRefreshHz": 240,
          "cursorChannel": true
        },
        "audio": {
          "codec": "opus",
          "channels": 2,
          "sampleRate": 48000,
          "frameUs": 5000,
          "soundStrategy": "virtual_sink"
        },
        "reportEveryFrames": 1,
        "maxFrameBytes": 4194304,
        "telemetry": {
          "captureUs": 620,
          "encodeUs": 1150,
          "hostQueueUs": 180,
          "networkRttUs": 480,
          "clientDecodeUs": 1820,
          "clientPipelineUs": 2400,
          "fps": 120,
          "bitrateBps": 42500000,
          "targetBitrateBps": 45000000,
          "lossPerMillion": 0,
          "codec": "hevc",
          "hdr": "hdr10",
          "displayMode": "virtual_driver_encode",
          "strategyActive": "virtual_driver_encode",
          "soundStrategyActive": "virtual_sink",
          "encoderName": "NVIDIA GeForce RTX 4090 (NVENC)",
          "softwareEncoder": false
        }
      },
      "ended": null
    }
    """

    static let legacyStateJSON = """
    {
      "epoch": 2,
      "video": {"on":"self"},
      "audio": {"on":"self","route":"picture"},
      "stream": {
        "id": 7,
        "port": 9880,
        "salt": "00112233445566778899aabbccddeeff",
        "viewerTag": "1e79070dc43a730d",
        "aead": "chacha20poly1305",
        "video": {"codec":"h264","width":1920,"height":1080,"fps":60},
        "audio": {"codec":"opus","channels":2,"sampleRate":48000,"frameUs":5000}
      }
    }
    """
}

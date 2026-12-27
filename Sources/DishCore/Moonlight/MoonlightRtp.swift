// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Clean-room RTP video & audio packet codecs for Moonlight / Sunshine /
// Apollo / Vibepollo / Wolf / Punktfunk streams (LGPL-3.0, zero GPL code):
// - 12-byte RFC 3550 RTP header
// - 16-byte `NV_VIDEO_PACKET` header + 8-byte shard-0 frame header
// - Optional `SS_ENC_VIDEO` AES-128-GCM video datagram opening
// - RTP Audio (Opus 5 ms) + RS(6,4) parity header + AES-128-CBC decryption

import CommonCrypto
import CryptoKit
import Foundation

/// Parsed 12-byte RFC 3550 RTP header.
public struct MoonlightRtpHeader: Equatable, Sendable {
    public static let byteCount = 12
    public static let videoPayloadType: UInt8 = 96
    public static let audioPayloadType: UInt8 = 97
    public static let audioFecPayloadType: UInt8 = 127

    public let version: UInt8
    public let hasPadding: Bool
    public let hasExtension: Bool
    public let csrcCount: UInt8
    public let marker: Bool
    public let payloadType: UInt8
    public let sequenceNumber: UInt16
    public let timestamp: UInt32
    public let ssrc: UInt32
    public let headerBytes: Int

    public static func parse(_ raw: UnsafeRawBufferPointer) -> MoonlightRtpHeader? {
        guard raw.count >= byteCount else { return nil }
        let b0 = raw[0]
        let version = b0 >> 6
        guard version == 2 else { return nil }
        let hasPadding = (b0 & 0x20) != 0
        let hasExtension = (b0 & 0x10) != 0
        let csrcCount = b0 & 0x0F
        let b1 = raw[1]
        let marker = (b1 & 0x80) != 0
        let payloadType = b1 & 0x7F
        let seq = (UInt16(raw[2]) << 8) | UInt16(raw[3])
        let ts = (UInt32(raw[4]) << 24) | (UInt32(raw[5]) << 16) | (UInt32(raw[6]) << 8) | UInt32(raw[7])
        let ssrc = (UInt32(raw[8]) << 24) | (UInt32(raw[9]) << 16) | (UInt32(raw[10]) << 8) | UInt32(raw[11])
        var offset = byteCount + Int(csrcCount) * 4
        if hasExtension {
            guard raw.count >= offset + 4 else { return nil }
            let extWords = (Int(raw[offset + 2]) << 8) | Int(raw[offset + 3])
            offset += 4 + extWords * 4
        }
        guard offset <= raw.count else { return nil }
        return MoonlightRtpHeader(
            version: version,
            hasPadding: hasPadding,
            hasExtension: hasExtension,
            csrcCount: csrcCount,
            marker: marker,
            payloadType: payloadType,
            sequenceNumber: seq,
            timestamp: ts,
            ssrc: ssrc,
            headerBytes: offset
        )
    }
}

/// Parsed 16-byte `NV_VIDEO_PACKET` header immediately following the RTP header.
public struct MoonlightVideoPacketHeader: Equatable, Sendable {
    public static let byteCount = 16
    public static let frameHeaderBytes = 8

    public static let flagContainsPicData: UInt8 = 0x01
    public static let flagEndOfFrame: UInt8 = 0x02
    public static let flagStartOfFrame: UInt8 = 0x04

    public let streamPacketIndex: UInt32
    public let frameIndex: UInt32
    public let flags: UInt8
    public let fecShardIndex: Int
    public let fecDataShards: Int
    public let fecPercentage: Int
    public let blockIndex: Int
    public let lastBlockIndex: Int
    /// Byte offset immediately after the 16-byte `NV_VIDEO_PACKET` header.
    /// Shard 0 keeps its 8-byte frame header intact until after FEC reassembly.
    public let payloadOffset: Int
    public let isParityShard: Bool
    /// True on shard 0 of data frames carrying the 8-byte per-frame metadata prefix.
    public let hasFrameHeaderPrefix: Bool

    /// Byte offset of the encoded video bitstream inside this packet.
    public var bitstreamOffset: Int {
        hasFrameHeaderPrefix ? (payloadOffset + Self.frameHeaderBytes) : payloadOffset
    }

    /// Parses the 16-byte `NV_VIDEO_PACKET` header at `offset` inside `raw`.
    public static func parse(_ raw: UnsafeRawBufferPointer, offset: Int) -> MoonlightVideoPacketHeader? {
        guard raw.count >= offset + byteCount else { return nil }
        let streamPktIdx = readU32LE(raw, offset) >> 8
        let frameIdx = readU32LE(raw, offset + 4)
        let flags = raw[offset + 8]
        let multiFecFlags = raw[offset + 10]
        let multiFecBlocks = raw[offset + 11]
        let fecInfo = readU32LE(raw, offset + 12)

        let shardIdx = Int((fecInfo >> 12) & 0x3FF)
        let dataShards = Int((fecInfo >> 22) & 0x3FF)
        let fecPercent = Int((fecInfo >> 4) & 0xFF)
        let blockIdx = Int((multiFecBlocks >> 4) & 0x03)
        let lastBlockIdx = Int((multiFecBlocks >> 6) & 0x03)
        let isLastBlockMarker = (multiFecFlags & 0x10) != 0
        let effectiveLastBlock = isLastBlockMarker ? max(lastBlockIdx, blockIdx) : lastBlockIdx

        let isParity = dataShards > 0 && shardIdx >= dataShards
        let payloadOffset = offset + byteCount
        let hasFrameHeader = !isParity
            && blockIdx == 0
            && shardIdx == 0
            && (flags & flagStartOfFrame) != 0
            && raw.count >= payloadOffset + frameHeaderBytes
        return MoonlightVideoPacketHeader(
            streamPacketIndex: streamPktIdx,
            frameIndex: frameIdx,
            flags: flags,
            fecShardIndex: shardIdx,
            fecDataShards: dataShards,
            fecPercentage: fecPercent,
            blockIndex: blockIdx,
            lastBlockIndex: effectiveLastBlock,
            payloadOffset: payloadOffset,
            isParityShard: isParity,
            hasFrameHeaderPrefix: hasFrameHeader
        )
    }

    /// Number of parity shards in a block of `dataShards` at `fecPercentage`.
    public static func parityShardCount(dataShards: Int, fecPercentage: Int) -> Int {
        guard dataShards > 0, fecPercentage > 0 else { return 0 }
        return max(1, (dataShards * fecPercentage + 99) / 100)
    }
}

/// Clean-room Sunshine `SS_ENC_VIDEO` AES-128-GCM video datagram crypto.
public enum MoonlightVideoCrypto {
    public static let tagBytes = 16
    public static let headerPrefixBytes = 12 // 4-byte IV seq + 4-byte frame + 4-byte flags/reserved

    /// Decrypts an `SS_ENC_VIDEO` datagram: `[ivSeq u32 LE][ciphertext...][tag 16B]`.
    public static func openVideoDatagram(_ raw: UnsafeRawBufferPointer, key: SymmetricKey) -> Data? {
        guard raw.count > 4 + tagBytes, let base = raw.baseAddress else { return nil }
        let seq = readU32LE(raw, 0)
        // 12-byte stack nonce: [seq u32 LE][0, 0, 0, 0][0, 0, 'V'(0x56), 0]
        var nonceWords: (UInt32, UInt32, UInt32) = (seq.littleEndian, 0, UInt32(0x0056_0000).littleEndian)
        let nonce: AES.GCM.Nonce? = withUnsafeBytes(of: &nonceWords) { try? AES.GCM.Nonce(data: $0) }
        guard let nonce else { return nil }
        let cipherLen = raw.count - 4 - tagBytes
        let ciphertext = UnsafeRawBufferPointer(start: base.advanced(by: 4), count: cipherLen)
        let tag = UnsafeRawBufferPointer(start: base.advanced(by: 4 + cipherLen), count: tagBytes)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag) else {
            return nil
        }
        return try? AES.GCM.open(box, using: key)
    }
}

/// Parsed Moonlight RTP Audio FEC (`RS(6,4)`) parity header (12 bytes after RTP header).
public struct MoonlightAudioFecHeader: Equatable, Sendable {
    public static let byteCount = 12
    public static let dataShards = 4
    public static let parityShards = 2

    public let shardIndex: Int
    public let payloadType: UInt8
    public let baseSequenceNumber: UInt16
    public let baseTimestamp: UInt32
    public let ssrc: UInt32
    public let payloadOffset: Int

    public static func parse(_ raw: UnsafeRawBufferPointer, offset: Int) -> MoonlightAudioFecHeader? {
        guard raw.count >= offset + byteCount else { return nil }
        let shardIndex = Int(raw[offset])
        let payloadType = raw[offset + 1]
        let baseSeq = (UInt16(raw[offset + 2]) << 8) | UInt16(raw[offset + 3])
        let baseTs = (UInt32(raw[offset + 4]) << 24)
            | (UInt32(raw[offset + 5]) << 16)
            | (UInt32(raw[offset + 6]) << 8)
            | UInt32(raw[offset + 7])
        let ssrc = (UInt32(raw[offset + 8]) << 24)
            | (UInt32(raw[offset + 9]) << 16)
            | (UInt32(raw[offset + 10]) << 8)
            | UInt32(raw[offset + 11])
        return MoonlightAudioFecHeader(
            shardIndex: shardIndex,
            payloadType: payloadType,
            baseSequenceNumber: baseSeq,
            baseTimestamp: baseTs,
            ssrc: ssrc,
            payloadOffset: offset + byteCount
        )
    }
}

/// Clean-room Moonlight AES-128-CBC audio decryption (`rikey`, IV = BE32(`rikeyId + rtpSeq`) + 12 zero bytes).
public enum MoonlightAudioCrypto {
    /// Decrypts a PKCS#7-padded AES-128-CBC audio payload into `destination`.
    /// Returns decrypted byte count on success, or nil on key/padding mismatch.
    public static func decryptCbc(
        ciphertext: UnsafeRawBufferPointer,
        rikey: Data,
        rikeyId: Int32,
        rtpSequence: UInt16,
        into destination: UnsafeMutableRawBufferPointer
    ) -> Int? {
        guard rikey.count == kCCKeySizeAES128,
              ciphertext.count >= kCCBlockSizeAES128,
              ciphertext.count % kCCBlockSizeAES128 == 0,
              destination.count >= ciphertext.count,
              let srcBase = ciphertext.baseAddress,
              let dstBase = destination.baseAddress else { return nil }
        let ivSeed = UInt32(bitPattern: rikeyId) &+ UInt32(rtpSequence)
        var ivWords: (UInt32, UInt32, UInt32, UInt32) = (ivSeed.bigEndian, 0, 0, 0)
        var outBytes = 0
        let status: CCCryptorStatus = rikey.withUnsafeBytes { keyRaw in
            withUnsafePointer(to: &ivWords) { ivPtr in
                guard let keyBase = keyRaw.baseAddress else { return CCCryptorStatus(kCCParamError) }
                return CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    keyBase,
                    kCCKeySizeAES128,
                    ivPtr,
                    srcBase,
                    ciphertext.count,
                    dstBase,
                    destination.count,
                    &outBytes
                )
            }
        }
        guard status == kCCSuccess, outBytes > 0 else { return nil }
        return outBytes
    }

    /// Encrypts an audio payload using AES-128-CBC + PKCS#7 (used in unit tests).
    public static func encryptCbc(
        plaintext: Data,
        rikey: Data,
        rikeyId: Int32,
        rtpSequence: UInt16
    ) -> Data? {
        guard rikey.count == kCCKeySizeAES128 else { return nil }
        let ivSeed = UInt32(bitPattern: rikeyId) &+ UInt32(rtpSequence)
        var ivWords: (UInt32, UInt32, UInt32, UInt32) = (ivSeed.bigEndian, 0, 0, 0)
        var out = Data(count: plaintext.count + kCCBlockSizeAES128)
        var outBytes = 0
        let status: CCCryptorStatus = rikey.withUnsafeBytes { keyRaw in
            plaintext.withUnsafeBytes { ptRaw in
                out.withUnsafeMutableBytes { outRaw in
                    withUnsafePointer(to: &ivWords) { ivPtr in
                        guard let keyPtr = keyRaw.baseAddress,
                              let ptPtr = ptRaw.baseAddress,
                              let outPtr = outRaw.baseAddress else { return CCCryptorStatus(kCCParamError) }
                        return CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr,
                            kCCKeySizeAES128,
                            ivPtr,
                            ptPtr,
                            plaintext.count,
                            outPtr,
                            outRaw.count,
                            &outBytes
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outBytes
        return out
    }
}

private func readU32LE(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    UInt32(raw[offset])
        | (UInt32(raw[offset + 1]) << 8)
        | (UInt32(raw[offset + 2]) << 16)
        | (UInt32(raw[offset + 3]) << 24)
}

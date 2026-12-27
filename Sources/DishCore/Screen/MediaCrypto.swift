// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Media-lane key derivation, viewer tag, AES-256-GCM / ChaCha20-Poly1305-IETF
// datagram sealing & opening, and the 16,384-packet sliding replay window
// (satellite/docs/contract.md §The media lane).

import CryptoKit
import Foundation

/// Direction byte for media-lane HKDF key derivation.
public enum MediaDirection: UInt8, Sendable, Equatable {
    case up = 0x00
    case down = 0x01
}

/// Cipher offered in `viewer.aead` and chosen in `stream.aead`.
public enum MediaAead: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case aes256gcm
    case chacha20poly1305
}

/// Validation errors before or during media-lane AEAD processing.
public enum MediaCryptoError: Error, Equatable, Sendable {
    case malformedDatagram
    case wrongStreamId
    case authenticationFailed
}

/// Cleartext 12-byte prefix of every media-lane datagram: `streamId(4 BE) | packetNumber(8 BE)`.
public struct MediaDatagramHeader: Equatable, Sendable {
    public let streamId: UInt32
    public let packetNumber: UInt64

    public init(streamId: UInt32, packetNumber: UInt64) {
        self.streamId = streamId
        self.packetNumber = packetNumber
    }
}

/// Stateless media-lane crypto primitives matching `screen-v1.json` byte-for-byte.
public enum MediaCrypto {

    /// Offer AES-256-GCM ahead of ChaCha20-Poly1305 only when the CPU has
    /// hardware AES instructions; otherwise offer ChaCha20-Poly1305 alone.
    public static func preferredAeads(hardwareAesAvailable: Bool) -> [MediaAead] {
        hardwareAesAvailable ? [.aes256gcm, .chacha20poly1305] : [.chacha20poly1305]
    }

    /// `mediaKey(dir) = HKDF-SHA256(ikm = pairingKey, salt = streamSalt || viewerSalt,
    /// info = "satellite-media-v1" || dir(1) || streamId(4 BE))`, 32 bytes.
    public static func deriveMediaKey(
        pairingKey: Data,
        streamSalt: Data,
        viewerSalt: Data,
        streamId: UInt32,
        direction: MediaDirection
    ) -> SymmetricKey {
        var salt = Data(capacity: streamSalt.count + viewerSalt.count)
        salt.append(streamSalt)
        salt.append(viewerSalt)
        var info = Data(capacity: ScreenMediaConstants.mediaHkdfInfoPrefix.utf8.count + 5)
        info.append(contentsOf: ScreenMediaConstants.mediaHkdfInfoPrefix.utf8)
        info.append(direction.rawValue)
        info.append(contentsOf: SessionCrypto.bigEndianBytes(streamId))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingKey),
            salt: salt,
            info: info,
            outputByteCount: ProtocolConstants.cryptoKeySize
        )
    }

    /// `viewerTag = SHA-256("satellite-viewer-tag" || viewerSalt)[0..<8]`.
    public static func viewerTag(viewerSalt: Data) -> Data {
        var input = Data(capacity: ScreenMediaConstants.viewerTagPrefix.utf8.count + viewerSalt.count)
        input.append(contentsOf: ScreenMediaConstants.viewerTagPrefix.utf8)
        input.append(viewerSalt)
        let digest = SHA256.hash(data: input)
        return Data(digest.prefix(ScreenMediaConstants.viewerTagBytes))
    }

    /// Lowercase 16-hex rendering of `viewerTag(viewerSalt:)`.
    public static func viewerTagHex(viewerSalt: Data) -> String {
        hexEncodeLower(viewerTag(viewerSalt: viewerSalt))
    }

    /// Parse the 12-byte cleartext header; nil when shorter than header + tag.
    public static func parseHeader(_ datagram: Data) -> MediaDatagramHeader? {
        datagram.withUnsafeBytes { parseHeader($0) }
    }

    /// Parse the 12-byte cleartext header in place.
    @inlinable
    public static func parseHeader(_ datagram: UnsafeRawBufferPointer) -> MediaDatagramHeader? {
        guard datagram.count >= ScreenMediaConstants.clearHeaderBytes + ScreenMediaConstants.authTagBytes else {
            return nil
        }
        let streamId = loadU32BE(datagram, at: 0)
        let high = UInt64(loadU32BE(datagram, at: 4))
        let low = UInt64(loadU32BE(datagram, at: 8))
        return MediaDatagramHeader(streamId: streamId, packetNumber: (high << 32) | low)
    }

    /// Seal one media-lane datagram: `streamId(4 BE) | packetNumber(8 BE) | ciphertext | tag(16)`.
    public static func sealDatagram(
        aead: MediaAead,
        key: SymmetricKey,
        streamId: UInt32,
        packetNumber: UInt64,
        inner: Data
    ) throws -> Data {
        var headerTuple = headerBytesTuple(streamId: streamId, packetNumber: packetNumber)
        var nonceTuple = nonceBytesTuple(packetNumber: packetNumber)
        return try withUnsafeBytes(of: &headerTuple) { headerBuf in
            try withUnsafeBytes(of: &nonceTuple) { nonceBuf in
                var out = Data(capacity: ScreenMediaConstants.clearHeaderBytes + inner.count + ScreenMediaConstants.authTagBytes)
                out.append(contentsOf: headerBuf)
                switch aead {
                case .chacha20poly1305:
                    let sealed = try ChaChaPoly.seal(
                        inner,
                        using: key,
                        nonce: ChaChaPoly.Nonce(data: nonceBuf),
                        authenticating: headerBuf
                    )
                    out.append(sealed.ciphertext)
                    out.append(sealed.tag)
                case .aes256gcm:
                    let sealed = try AES.GCM.seal(
                        inner,
                        using: key,
                        nonce: AES.GCM.Nonce(data: nonceBuf),
                        authenticating: headerBuf
                    )
                    out.append(sealed.ciphertext)
                    out.append(sealed.tag)
                }
                return out
            }
        }
    }

    /// Open and authenticate one media-lane datagram, verifying `streamId`.
    public static func openDatagram(
        _ datagram: Data,
        aead: MediaAead,
        key: SymmetricKey,
        expectedStreamId: UInt32
    ) throws -> (header: MediaDatagramHeader, inner: Data) {
        try datagram.withUnsafeBytes { raw in
            try openDatagram(raw, aead: aead, key: key, expectedStreamId: expectedStreamId)
        }
    }

    /// Open and authenticate one media-lane datagram from a raw buffer using a
    /// stack-allocated 12-byte nonce tuple (zero nonce/header heap allocations).
    public static func openDatagram(
        _ datagram: UnsafeRawBufferPointer,
        aead: MediaAead,
        key: SymmetricKey,
        expectedStreamId: UInt32
    ) throws -> (header: MediaDatagramHeader, inner: Data) {
        guard let header = parseHeader(datagram) else {
            throw MediaCryptoError.malformedDatagram
        }
        guard header.streamId == expectedStreamId else {
            throw MediaCryptoError.wrongStreamId
        }
        let aad = UnsafeRawBufferPointer(rebasing: datagram[..<ScreenMediaConstants.clearHeaderBytes])
        let boxStart = ScreenMediaConstants.clearHeaderBytes
        let tagStart = datagram.count - ScreenMediaConstants.authTagBytes
        let ciphertext = UnsafeRawBufferPointer(rebasing: datagram[boxStart ..< tagStart])
        let tag = UnsafeRawBufferPointer(rebasing: datagram[tagStart...])
        var nonceTuple = nonceBytesTuple(packetNumber: header.packetNumber)
        do {
            let plain: Data = try withUnsafeBytes(of: &nonceTuple) { nonceBuf in
                switch aead {
                case .chacha20poly1305:
                    try ChaChaPoly.open(
                        ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonceBuf), ciphertext: ciphertext, tag: tag),
                        using: key,
                        authenticating: aad
                    )
                case .aes256gcm:
                    try AES.GCM.open(
                        AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceBuf), ciphertext: ciphertext, tag: tag),
                        using: key,
                        authenticating: aad
                    )
                }
            }
            return (header, plain)
        } catch {
            throw MediaCryptoError.authenticationFailed
        }
    }

    /// Stack-allocated 12-byte value for AAD headers and AEAD nonces (zero heap allocation).
    private struct TwelveByteBuffer {
        var b0: UInt8
        var b1: UInt8
        var b2: UInt8
        var b3: UInt8
        var b4: UInt8
        var b5: UInt8
        var b6: UInt8
        var b7: UInt8
        var b8: UInt8
        var b9: UInt8
        var b10: UInt8
        var b11: UInt8
    }

    private static func headerBytesTuple(streamId: UInt32, packetNumber: UInt64) -> TwelveByteBuffer {
        TwelveByteBuffer(
            b0: UInt8(truncatingIfNeeded: streamId >> 24),
            b1: UInt8(truncatingIfNeeded: streamId >> 16),
            b2: UInt8(truncatingIfNeeded: streamId >> 8),
            b3: UInt8(truncatingIfNeeded: streamId),
            b4: UInt8(truncatingIfNeeded: packetNumber >> 56),
            b5: UInt8(truncatingIfNeeded: packetNumber >> 48),
            b6: UInt8(truncatingIfNeeded: packetNumber >> 40),
            b7: UInt8(truncatingIfNeeded: packetNumber >> 32),
            b8: UInt8(truncatingIfNeeded: packetNumber >> 24),
            b9: UInt8(truncatingIfNeeded: packetNumber >> 16),
            b10: UInt8(truncatingIfNeeded: packetNumber >> 8),
            b11: UInt8(truncatingIfNeeded: packetNumber)
        )
    }

    private static func nonceBytesTuple(packetNumber: UInt64) -> TwelveByteBuffer {
        TwelveByteBuffer(
            b0: 0,
            b1: 0,
            b2: 0,
            b3: 0,
            b4: UInt8(truncatingIfNeeded: packetNumber >> 56),
            b5: UInt8(truncatingIfNeeded: packetNumber >> 48),
            b6: UInt8(truncatingIfNeeded: packetNumber >> 40),
            b7: UInt8(truncatingIfNeeded: packetNumber >> 32),
            b8: UInt8(truncatingIfNeeded: packetNumber >> 24),
            b9: UInt8(truncatingIfNeeded: packetNumber >> 16),
            b10: UInt8(truncatingIfNeeded: packetNumber >> 8),
            b11: UInt8(truncatingIfNeeded: packetNumber)
        )
    }

    static func bigEndianBytes64(_ value: UInt64) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: value >> 56),
            UInt8(truncatingIfNeeded: value >> 48),
            UInt8(truncatingIfNeeded: value >> 40),
            UInt8(truncatingIfNeeded: value >> 32),
            UInt8(truncatingIfNeeded: value >> 24),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value)
        ]
    }
}

/// 16,384-packet sliding replay window plus 1-second `maxLossRun` tracking.
/// Call `shouldAccept(_:)` before AEAD open and `commit(_:nowUs:)` ONLY after
/// AEAD authentication succeeds so forged headers never advance the window.
public struct ReplayWindow: Sendable, Equatable {
    private struct LossRun: Sendable, Equatable {
        var start: UInt64
        var end: UInt64
        var timeUs: UInt64

        var length: UInt64 {
            end &- start &+ 1
        }
    }

    private static let wordCount = ScreenMediaConstants.replayWindowSize / 64 + 1
    private static let maxTrackedRuns = 256

    public private(set) var hasAccepted = false
    public private(set) var highestPacket: UInt64 = 0
    public private(set) var receivedPackets: UInt64 = 0
    private var words = [UInt64](repeating: 0, count: wordCount)
    private var lossRuns: [LossRun] = []

    public init() {}

    /// Pure pre-authentication check: returns false for duplicates or packets
    /// strictly older than the 16,384-packet window.
    public func shouldAccept(_ packetNumber: UInt64) -> Bool {
        guard hasAccepted else { return true }
        if packetNumber > highestPacket {
            return true
        }
        let delta = highestPacket &- packetNumber
        guard delta <= UInt64(ScreenMediaConstants.replayWindowSize) else {
            return false
        }
        return !isBitSet(packetNumber)
    }

    /// Record an authenticated packet number in the window and update loss runs.
    public mutating func commit(_ packetNumber: UInt64, nowUs: UInt64) {
        if !hasAccepted {
            hasAccepted = true
            highestPacket = packetNumber
            receivedPackets = 1
            setBit(packetNumber)
            return
        }
        if packetNumber > highestPacket {
            let advance = packetNumber &- highestPacket
            if advance > 1 {
                recordLossRun(start: highestPacket &+ 1, end: packetNumber &- 1, nowUs: nowUs)
            }
            clearAdvancedWords(from: highestPacket, to: packetNumber)
            highestPacket = packetNumber
            setBit(packetNumber)
            receivedPackets &+= 1
        } else {
            let delta = highestPacket &- packetNumber
            guard delta <= UInt64(ScreenMediaConstants.replayWindowSize), !isBitSet(packetNumber) else {
                return
            }
            setBit(packetNumber)
            receivedPackets &+= 1
            fillOutOfOrderPacket(packetNumber)
        }
    }

    /// Longest run of still-missing packet numbers detected within the last second.
    public mutating func maxLossRun(nowUs: UInt64) -> UInt16 {
        pruneLossRuns(nowUs: nowUs)
        var longest: UInt64 = 0
        for run in lossRuns where run.length > longest {
            longest = run.length
        }
        return UInt16(min(longest, UInt64(UInt16.max)))
    }

    private mutating func recordLossRun(start: UInt64, end: UInt64, nowUs: UInt64) {
        pruneLossRuns(nowUs: nowUs)
        lossRuns.append(LossRun(start: start, end: end, timeUs: nowUs))
        if lossRuns.count > Self.maxTrackedRuns {
            lossRuns.removeFirst(lossRuns.count - Self.maxTrackedRuns)
        }
    }

    private mutating func fillOutOfOrderPacket(_ packetNumber: UInt64) {
        guard let idx = lossRuns.firstIndex(where: { packetNumber >= $0.start && packetNumber <= $0.end }) else {
            return
        }
        let run = lossRuns[idx]
        if run.start == run.end {
            lossRuns.remove(at: idx)
        } else if packetNumber == run.start {
            lossRuns[idx].start = packetNumber &+ 1
        } else if packetNumber == run.end {
            lossRuns[idx].end = packetNumber &- 1
        } else {
            lossRuns[idx].end = packetNumber &- 1
            lossRuns.insert(LossRun(start: packetNumber &+ 1, end: run.end, timeUs: run.timeUs), at: idx + 1)
        }
    }

    private mutating func pruneLossRuns(nowUs: UInt64) {
        lossRuns.removeAll { nowUs >= $0.timeUs && (nowUs &- $0.timeUs) > ScreenMediaConstants.lossRunWindowUs }
    }

    private mutating func clearAdvancedWords(from oldHighest: UInt64, to newHighest: UInt64) {
        let oldWord = oldHighest >> 6
        let newWord = newHighest >> 6
        guard newWord > oldWord else { return }
        let wordAdvance = newWord &- oldWord
        if wordAdvance >= UInt64(Self.wordCount) {
            var idx = 0
            while idx < Self.wordCount {
                words[idx] = 0
                idx += 1
            }
            return
        }
        var step: UInt64 = 1
        while step <= wordAdvance {
            let slot = Int((oldWord &+ step) % UInt64(Self.wordCount))
            words[slot] = 0
            step &+= 1
        }
    }

    private func wordIndex(_ packetNumber: UInt64) -> Int {
        Int((packetNumber >> 6) % UInt64(Self.wordCount))
    }

    private func isBitSet(_ packetNumber: UInt64) -> Bool {
        (words[wordIndex(packetNumber)] & (1 << (packetNumber & 63))) != 0
    }

    private mutating func setBit(_ packetNumber: UInt64) {
        words[wordIndex(packetNumber)] |= 1 << (packetNumber & 63)
    }
}

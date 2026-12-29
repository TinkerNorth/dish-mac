// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Authenticated artwork fetch result supporting `If-None-Match` / `304 Not Modified` (D-104).
package enum AppArtFetchResult: Equatable, Sendable {
    case image(Data, etag: String?)
    case notModified
    case unavailable
}

/// D-104 magic-byte & 4 MiB safety checks for authenticated LAN artwork payloads.
package enum AppArtValidation {
    package static let maxBytes = 4 * 1024 * 1024

    /// Deterministic 16-hex host prefix so `AppArtworkCache.evictHost(connectionId:)`
    /// can locate and delete every cached image for a forgotten PC cleanly in O(N).
    package static func hostHexPrefix(connectionId: String) -> String {
        hexEncodeLower(SHA256.hash(data: Data("host:\(connectionId)".utf8)).prefix(8))
    }

    /// Deterministic traversal-safe 64-hex filename stem for `(connectionId, appId, variant)`:
    /// 16-hex host prefix + 48-hex item SHA-256 digest (64 lowercase hex digits total).
    package static func sha256DiskStem(connectionId: String, appId: String, variant: ScreenAppArtVariant) -> String {
        let hostPrefix = hostHexPrefix(connectionId: connectionId)
        let input = "\(connectionId)\u{0}\(appId)\u{0}\(variant.rawValue)"
        let itemSuffix = hexEncodeLower(SHA256.hash(data: Data(input.utf8)).prefix(24))
        return hostPrefix + itemSuffix
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let jpegPrefix: [UInt8] = [0xFF, 0xD8, 0xFF]
    private static let riffPrefix: [UInt8] = [0x52, 0x49, 0x46, 0x46]
    private static let webpMarker: [UInt8] = [0x57, 0x45, 0x42, 0x50]

    /// Verifies full 8-byte PNG (`89 50 4E 47 0D 0A 1A 0A`), JPEG (`FF D8 FF`), or WebP (`RIFF....WEBP`) magic bytes.
    package static func hasRecognizedImageMagic(_ data: Data) -> Bool {
        if data.count >= pngSignature.count, data.prefix(pngSignature.count).elementsEqual(pngSignature) {
            return true
        }
        if data.count >= jpegPrefix.count, data.prefix(jpegPrefix.count).elementsEqual(jpegPrefix) {
            return true
        }
        return data.count >= 12
            && data.prefix(4).elementsEqual(riffPrefix)
            && data.dropFirst(8).prefix(4).elementsEqual(webpMarker)
    }
}

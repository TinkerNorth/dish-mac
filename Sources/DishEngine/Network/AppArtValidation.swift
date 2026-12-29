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
        let digest = SHA256.hash(data: Data("host:\(connectionId)".utf8))
        return digest.prefix(8).map { String(format: "%02x", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined()
    }

    /// Deterministic traversal-safe 64-hex filename stem for `(connectionId, appId, variant)`:
    /// 16-hex host prefix + 48-hex item SHA-256 digest (64 lowercase hex digits total).
    package static func sha256DiskStem(connectionId: String, appId: String, variant: ScreenAppArtVariant) -> String {
        let hostPrefix = hostHexPrefix(connectionId: connectionId)
        let input = "\(connectionId)\u{0}\(appId)\u{0}\(variant.rawValue)"
        let digest = SHA256.hash(data: Data(input.utf8))
        let itemSuffix = digest.prefix(24).map { String(format: "%02x", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined()
        return hostPrefix + itemSuffix
    }

    /// Verifies PNG (`89 50 4E 47`), JPEG (`FF D8 FF`), or WebP (`RIFF....WEBP`) magic bytes.
    package static func hasRecognizedImageMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.index(data.startIndex, offsetBy: 1)]
        let b2 = data[data.index(data.startIndex, offsetBy: 2)]
        let b3 = data[data.index(data.startIndex, offsetBy: 3)]
        if b0 == 0x89, b1 == 0x50, b2 == 0x4E, b3 == 0x47 {
            return true
        }
        if b0 == 0xFF, b1 == 0xD8, b2 == 0xFF {
            return true
        }
        if data.count >= 12,
           b0 == 0x52, b1 == 0x49, b2 == 0x46, b3 == 0x46,
           data[data.index(data.startIndex, offsetBy: 8)] == 0x57,
           data[data.index(data.startIndex, offsetBy: 9)] == 0x45,
           data[data.index(data.startIndex, offsetBy: 10)] == 0x42,
           data[data.index(data.startIndex, offsetBy: 11)] == 0x50
        {
            return true
        }
        return false
    }
}

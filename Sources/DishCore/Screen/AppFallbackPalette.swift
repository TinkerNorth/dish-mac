// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Canonical 64-bit unsigned FNV-1a fallback artwork palette hash and monogram
// generator (D-104, D-108). ASCII-only byte lowercasing + unsigned bitwise
// mask `(h & 7)` guarantees 100% bit-identical output across C++, Kotlin,
// Swift, Python, and TypeScript regardless of locale or Unicode case folding.

import Foundation

public enum AppFallbackPalette {
    public static let stopCount = 8
    private static let fnvOffsetBasis: UInt64 = 0xCBF2_9CE4_8422_2325
    private static let fnvPrime: UInt64 = 0x0000_0100_0000_01B3

    /// Computes the canonical 64-bit unsigned FNV-1a hash of `appId`'s UTF-8
    /// bytes with ASCII-only uppercase folding (`0x41...0x5A |= 0x20`).
    public static func fnv1a64(_ appId: String) -> UInt64 {
        var hash = fnvOffsetBasis
        for byte in appId.utf8 {
            let folded: UInt8 = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
            hash ^= UInt64(folded)
            hash &*= fnvPrime
        }
        return hash
    }

    /// Deterministic fallback palette bucket index in `0..<8`.
    public static func paletteIndex(for appId: String) -> Int {
        Int(fnv1a64(appId) & 7)
    }

    private static let leadingArticles: Set = ["the", "an", "a"]

    /// Concise 1-to-2 character uppercase monogram for a fallback tile.
    /// Strips one leading English article (`"The"`, `"An"`, `"A"`) when
    /// followed by a non-empty remainder so all five Dish clients match.
    public static func monogram(for title: String) -> String {
        let rawWords = title.split(whereSeparator: \.isWhitespace)
        let words = rawWords.count > 1 && leadingArticles.contains(rawWords[0].lowercased())
            ? rawWords.dropFirst()
            : rawWords[...]
        guard let first = words.first else {
            return "?"
        }
        if words.count >= 2, let second = words.dropFirst().first,
           let firstChar = first.first, let secondChar = second.first
        {
            return String([firstChar, secondChar]).uppercased()
        }
        return String(first.prefix(2)).uppercased()
    }
}

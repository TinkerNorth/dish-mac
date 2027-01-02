// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Zero-dependency deterministic SplitMix64 generator for stateful property
/// checks and parser fuzz corpus mutations (`DISH_PROP_SEED` overrides seed).
public struct PropGen: Sendable {
    public private(set) var state: UInt64

    public init(seed: UInt64 = PropGen.defaultSeed()) {
        state = seed
    }

    public static func defaultSeed() -> UInt64 {
        guard let raw = ProcessInfo.processInfo.environment["DISH_PROP_SEED"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return 0x5EED_2027_D154_0001 }
        if raw.hasPrefix("0x") || raw.hasPrefix("0X"), let hex = UInt64(raw.dropFirst(2), radix: 16) {
            return hex
        }
        return UInt64(raw) ?? 0x5EED_2027_D154_0001
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(bitPattern: Int64(range.upperBound - range.lowerBound)) &+ 1
        return range.lowerBound + Int(nextUInt64() % span)
    }

    public mutating func nextBool() -> Bool {
        (nextUInt64() & 1) == 1
    }

    public mutating func pick<T>(from items: [T]) -> T {
        items[Int(nextUInt64() % UInt64(items.count))]
    }

    public mutating func nextBytes(count: Int) -> [UInt8] {
        (0 ..< count).map { _ in UInt8(truncatingIfNeeded: nextUInt64()) }
    }

    public mutating func mutate(_ seed: Data, maxBytes: Int = 512) -> Data {
        var bytes = [UInt8](seed)
        switch nextUInt64() % 6 {
        case 0 where !bytes.isEmpty: bytes[nextInt(in: 0 ... (bytes.count - 1))] ^= UInt8(1 << (nextUInt64() & 7))
        case 1 where !bytes.isEmpty: bytes[nextInt(in: 0 ... (bytes.count - 1))] = UInt8(truncatingIfNeeded: nextUInt64())
        case 2 where !bytes.isEmpty: bytes = Array(bytes.prefix(nextInt(in: 0 ... bytes.count)))
        case 3 where bytes.count < maxBytes: bytes.insert(UInt8(truncatingIfNeeded: nextUInt64()), at: nextInt(in: 0 ... bytes.count))
        case 4 where !bytes.isEmpty: bytes.remove(at: nextInt(in: 0 ... (bytes.count - 1)))
        default: bytes.append(contentsOf: nextBytes(count: min(16, max(0, maxBytes - bytes.count))))
        }
        return Data(bytes)
    }

    public static func failureContext(seed: UInt64, sequence: Int, trace: [String], message: String) -> String {
        let hexSeed = String(format: "0x%016llX", seed)
        let tail = trace.suffix(25).joined(separator: " -> ")
        return "\(message) [replay: DISH_PROP_SEED=\(hexSeed) seq=\(sequence) trace=[\(tail)]]"
    }
}

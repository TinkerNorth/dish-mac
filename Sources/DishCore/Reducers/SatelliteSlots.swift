// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// How a satellite's controller indices are handed out. A session honours the
/// receiver's dynamic `maxControllers` up to 16 (`D-66`); each bound pad holds
/// the lowest index free when it bound, and keeps it until it lets go.
public enum SatelliteSlots {
    public static let maxPerSatellite = ProtocolConstants.maxControllersPerConnection

    /// The lowest index no bound pad holds within `capacity` (clamped to
    /// `0...maxPerSatellite`), or nil when the satellite is full.
    public static func lowestFreeIndex(taken: Set<Int>, capacity: Int = maxPerSatellite) -> Int? {
        let limit = min(max(capacity, 0), maxPerSatellite)
        return (0 ..< limit).first { !taken.contains($0) }
    }
}

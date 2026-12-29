// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// A pad's dead zones as the Dead zones page and the store keep them: the
// flats on the wire's scales (int16 stick, 0...255 trigger), the slider's
// percentages over those ranges, and the desktops' stored shape under
// `deadzone:<slotId>`, `{"s":…,"t":…}`.

import Foundation

public struct DeadzoneSetting: Equatable, Sendable {
    public let stickFlat: Int16
    public let triggerFlat: UInt8

    public static let stickRange = 32767
    public static let triggerRange = 255
    /// The sliders' travel, as on the desktops.
    public static let maxPercent = 30
    /// About 10 % of the stick range and 5 % of the trigger range: a noise
    /// floor that keeps a cheap pad from twitching at rest without clipping
    /// deliberate small inputs.
    public static let defaults = DeadzoneSetting(stickFlat: 3277, triggerFlat: 13)

    private struct StoredWire: Codable {
        let stick: Int
        let trigger: Int

        private enum CodingKeys: String, CodingKey {
            case stick = "s"
            case trigger = "t"
        }
    }

    public init(stickFlat: Int16, triggerFlat: UInt8) {
        self.stickFlat = stickFlat
        self.triggerFlat = triggerFlat
    }

    /// The slider's percentages, clamped to the travel.
    public init(stickPercent: Int, triggerPercent: Int) {
        let stick = rawFromPercent(stickPercent, range: Self.stickRange)
        let trigger = rawFromPercent(triggerPercent, range: Self.triggerRange)
        self.init(stickFlat: Int16(clamping: stick), triggerFlat: UInt8(clamping: trigger))
    }

    /// The stored shape; nil when nothing reads.
    public init?(storedJson: String?) {
        guard let storedJson,
              let wire = try? JSONDecoder().decode(StoredWire.self, from: Data(storedJson.utf8)) else { return nil }
        self.init(stickFlat: Int16(clamping: wire.stick), triggerFlat: UInt8(clamping: wire.trigger))
    }

    public var stickPercent: Int {
        percentOf(Int(stickFlat), range: Self.stickRange)
    }

    public var triggerPercent: Int {
        percentOf(Int(triggerFlat), range: Self.triggerRange)
    }

    public func withStickPercent(_ percent: Int) -> DeadzoneSetting {
        DeadzoneSetting(stickPercent: percent, triggerPercent: triggerPercent)
            .keepingTrigger(triggerFlat)
    }

    public func withTriggerPercent(_ percent: Int) -> DeadzoneSetting {
        DeadzoneSetting(stickPercent: stickPercent, triggerPercent: percent)
            .keepingStick(stickFlat)
    }

    public var storedJson: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let wire = StoredWire(stick: Int(stickFlat), trigger: Int(triggerFlat))
        guard let data = try? encoder.encode(wire), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private func keepingTrigger(_ flat: UInt8) -> DeadzoneSetting {
        DeadzoneSetting(stickFlat: stickFlat, triggerFlat: flat)
    }

    private func keepingStick(_ flat: Int16) -> DeadzoneSetting {
        DeadzoneSetting(stickFlat: flat, triggerFlat: triggerFlat)
    }
}

private func rawFromPercent(_ percent: Int, range: Int) -> Int {
    let clamped = min(max(percent, 0), DeadzoneSetting.maxPercent)
    let share = Double(clamped) / 100
    return Int((share * Double(range)).rounded())
}

private func percentOf(_ raw: Int, range: Int) -> Int {
    let share = Double(raw) / Double(range)
    return Int((share * 100).rounded())
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// The switches a controller carries on its own, beneath the global ones in
/// Settings: motion, rumble, light bar, the touchpad's pick (the pad render,
/// the host's mouse, or off), and the pad's own microphone and speaker. An
/// unwritten switch is on, the touchpad renders the pad, and the microphone is
/// off until asked.
package struct SlotPreferences: Hashable {
    package var motion = true
    package var rumble = true
    package var touchpad = TouchpadPick.pad
    /// Whether the touchpad pick was ever chosen for this controller; a
    /// Steam Controller's unchosen pick is its model's default instead.
    package var touchpadStored = false
    package var mic = false
    package var speaker = true
    package var lightbar = true

    package init(
        motion: Bool = true,
        rumble: Bool = true,
        touchpad: TouchpadPick = .pad,
        touchpadStored: Bool = false,
        mic: Bool = false,
        speaker: Bool = true,
        lightbar: Bool = true
    ) {
        self.motion = motion
        self.rumble = rumble
        self.touchpad = touchpad
        self.touchpadStored = touchpadStored
        self.mic = mic
        self.speaker = speaker
        self.lightbar = lightbar
    }
}

/// The preferences in force for a slot: the store's, with a Steam
/// Controller's trackpad pick resolved to the one the model offers, its
/// default when none was chosen, held to what the path carries. Every other
/// pad keeps its own pick.
package func effectiveSlotPreferences(
    stored: SlotPreferences?,
    trackpads: SteamTrackpads,
    typeOffersDs4: Bool,
    hostMouseControl: Bool
) -> SlotPreferences {
    var preferences = stored ?? SlotPreferences()
    guard trackpads != .none else { return preferences }
    let chosen = preferences.touchpadStored ? preferences.touchpad : nil
    preferences.touchpad = effectiveTrackpadPick(
        stored: chosen,
        trackpads: trackpads,
        typeOffersDs4: typeOffersDs4,
        hostMouseControl: hostMouseControl
    )
    return preferences
}

/// The switches a controller carries, for the intent that flips one.
package enum SlotSwitch: Equatable {
    case motion
    case rumble
    case touchpad
    case lightbar
    case mic
    case speaker
}

/// The switches that reach the wire and the hot path for one controller:
/// the global switch and the controller's own, both on. The pad's audio has no
/// global switch; the touchpad's pick is the controller's alone, sent at all
/// only while the global switch is on.
package func effectiveFlags(global: ForwardingFlags, slot: SlotPreferences) -> ForwardingFlags {
    ForwardingFlags(
        motion: global.motion && slot.motion,
        touchpad: global.touchpad && slot.touchpad.carriesSurface,
        rumble: global.rumble && slot.rumble,
        lightbar: global.lightbar && slot.lightbar,
        mic: slot.mic,
        speaker: slot.speaker,
        touchpadPick: slot.touchpad
    )
}

/// The per-controller switches, keyed by the slot's stable id, kept in
/// `UserDefaults` as the fleet keeps them: one JSON array per feature under
/// `motion_preferences`, `rumble_preferences` and `touchpad_preferences`,
/// each row `{"slotId": …, "enabled": …}`, and the touchpad's pick under
/// `touchpad_mode_preferences`, each row `{"slotId": …, "mode": …}` in the
/// wire's words. A pick never written reads the older on/off row, so an
/// upgrade keeps every switch. A garbled blob reads as an empty list: losing
/// the switches beats bricking startup.
@MainActor
package final class SlotPreferenceStore: StateSource<[String: SlotPreferences]> {

    static let motionKey = "motion_preferences"
    static let rumbleKey = "rumble_preferences"
    static let touchpadKey = "touchpad_preferences"
    static let touchpadModeKey = "touchpad_mode_preferences"
    static let micKey = "mic_preferences"
    static let speakerKey = "speaker_preferences"
    static let lightbarKey = "lightbar_preferences"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: Self.read(defaults))
    }

    /// A controller never switched reads as all on.
    package func preferences(for slotId: String) -> SlotPreferences {
        state[slotId] ?? SlotPreferences()
    }

    package func setMotion(_ enabled: Bool, for slotId: String) {
        update(slotId) { $0.motion = enabled }
    }

    package func setRumble(_ enabled: Bool, for slotId: String) {
        update(slotId) { $0.rumble = enabled }
    }

    /// The chip's click: off, or the pad render again.
    package func setTouchpad(_ enabled: Bool, for slotId: String) {
        update(slotId) {
            $0.touchpad = enabled ? .pad : .off
            $0.touchpadStored = true
        }
    }

    package func setTouchpadPick(_ pick: TouchpadPick, for slotId: String) {
        update(slotId) {
            $0.touchpad = pick
            $0.touchpadStored = true
        }
    }

    package func setMic(_ enabled: Bool, for slotId: String) {
        update(slotId) { $0.mic = enabled }
    }

    package func setSpeaker(_ enabled: Bool, for slotId: String) {
        update(slotId) { $0.speaker = enabled }
    }

    package func setLightbar(_ enabled: Bool, for slotId: String) {
        update(slotId) { $0.lightbar = enabled }
    }

    /// Forget every saved switch for a remembered controller.
    package func forget(_ slotId: String) {
        guard state[slotId] != nil else { return }
        updateState { current in
            var all = current
            all.removeValue(forKey: slotId)
            return all
        }
        write(state)
    }

    /// Twin-slot swaps carry controller-level switches across input-path changes.
    package func migrate(from oldSlotId: String, to newSlotId: String) {
        guard oldSlotId != newSlotId, let carried = state[oldSlotId] else { return }
        updateState { current in
            var all = current
            all.removeValue(forKey: oldSlotId)
            all[newSlotId] = carried
            return all
        }
        write(state)
    }

    private func update(_ slotId: String, _ change: (inout SlotPreferences) -> Void) {
        var next = preferences(for: slotId)
        change(&next)
        updateState { current in
            var all = current
            all[slotId] = next
            return all
        }
        write(state)
    }

    /// The on/off touchpad row is written beside the pick, so an older
    /// build of this app still reads a switch.
    private func write(_ all: [String: SlotPreferences]) {
        defaults.set(Self.rows(all) { $0.motion }, forKey: Self.motionKey)
        defaults.set(Self.rows(all) { $0.rumble }, forKey: Self.rumbleKey)
        defaults.set(Self.rows(all) { $0.touchpad.carriesSurface }, forKey: Self.touchpadKey)
        defaults.set(Self.modeRows(all), forKey: Self.touchpadModeKey)
        defaults.set(Self.rows(all) { $0.mic }, forKey: Self.micKey)
        defaults.set(Self.rows(all) { $0.speaker }, forKey: Self.speakerKey)
        defaults.set(Self.rows(all) { $0.lightbar }, forKey: Self.lightbarKey)
    }

    private struct EnabledRow: Codable {
        let enabled: Bool
        let slotId: String
    }

    private struct ModeRow: Codable {
        let mode: String
        let slotId: String
    }

    private struct LossyRow<Row: Decodable>: Decodable {
        let value: Row?

        init(from decoder: Decoder) throws {
            value = try? Row(from: decoder)
        }
    }

    /// One row per controller, in a stable order, as the fleet's JSON shape.
    private static func rows(_ all: [String: SlotPreferences], _ enabled: (SlotPreferences) -> Bool) -> String {
        encodeRows(all.keys.sorted().map { EnabledRow(enabled: enabled(all[$0] ?? SlotPreferences()), slotId: $0) })
    }

    /// Only a chosen pick is written, so an unchosen one reads as unchosen
    /// on the next launch.
    private static func modeRows(_ all: [String: SlotPreferences]) -> String {
        let chosen = all.keys.sorted().filter { all[$0]?.touchpadStored == true }
        return encodeRows(chosen.map { ModeRow(mode: (all[$0] ?? SlotPreferences()).touchpad.wireName, slotId: $0) })
    }

    private static func encodeRows(_ rows: [some Encodable]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(rows), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    private static func read(_ defaults: UserDefaults) -> [String: SlotPreferences] {
        var all: [String: SlotPreferences] = [:]
        for (slotId, enabled) in parse(defaults.string(forKey: motionKey)) {
            all[slotId, default: SlotPreferences()].motion = enabled
        }
        for (slotId, enabled) in parse(defaults.string(forKey: rumbleKey)) {
            all[slotId, default: SlotPreferences()].rumble = enabled
        }
        for (slotId, enabled) in parse(defaults.string(forKey: touchpadKey)) {
            all[slotId, default: SlotPreferences()].touchpad = enabled ? .pad : .off
        }
        for (slotId, mode) in parseModes(defaults.string(forKey: touchpadModeKey)) {
            all[slotId, default: SlotPreferences()].touchpad = mode
            all[slotId, default: SlotPreferences()].touchpadStored = true
        }
        for (slotId, enabled) in parse(defaults.string(forKey: micKey)) {
            all[slotId, default: SlotPreferences()].mic = enabled
        }
        for (slotId, enabled) in parse(defaults.string(forKey: speakerKey)) {
            all[slotId, default: SlotPreferences()].speaker = enabled
        }
        for (slotId, enabled) in parse(defaults.string(forKey: lightbarKey)) {
            all[slotId, default: SlotPreferences()].lightbar = enabled
        }
        return all
    }

    /// The rows of one feature's list; anything but a list of
    /// `{slotId, enabled}` rows reads as nothing written.
    static func parse(_ json: String?) -> [(String, Bool)] {
        guard let json, let decoded = try? JSONDecoder().decode([LossyRow<EnabledRow>].self, from: Data(json.utf8)) else { return [] }
        return decoded.compactMap(\.value).filter { !$0.slotId.isEmpty }.map { ($0.slotId, $0.enabled) }
    }

    /// The rows of the pick list; a row whose mode is not a wire word is
    /// skipped, so the on/off row beneath it still speaks.
    static func parseModes(_ json: String?) -> [(String, TouchpadPick)] {
        guard let json, let decoded = try? JSONDecoder().decode([LossyRow<ModeRow>].self, from: Data(json.utf8)) else { return [] }
        return decoded.compactMap(\.value)
            .filter { !$0.slotId.isEmpty && isValidTouchpadPickName($0.mode) }
            .map { ($0.slotId, TouchpadPick(wireName: $0.mode)) }
    }
}

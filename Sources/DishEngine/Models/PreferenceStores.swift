// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The scalar user preferences, each a `StateSource` straight over
// `UserDefaults`. Every setter persists and republishes, and is idempotent:
// a repeat set does not re-emit, so a subscriber cannot loop through its own
// write. The keys are the fleet's, so a profile reads the same on every Dish.

import DishCore
import DishKernel
import Foundation

/// This Mac's display name as shown to PCs during pairing and live sessions (D-72).
@MainActor
package final class DevicePreferenceStore: StateSource<String> {
    static let deviceNameKey = "device_name"

    private let defaults: UserDefaults
    private var cachedFallbackName: String?

    package init(defaults: UserDefaults = .standard, fallbackName: String? = nil) {
        self.defaults = defaults
        cachedFallbackName = fallbackName
        let stored = defaults.string(forKey: Self.deviceNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let initial: String
        if stored.isEmpty {
            let resolved = fallbackName ?? (Host.current().localizedName ?? "This Mac")
            cachedFallbackName = resolved
            initial = resolved
        } else {
            initial = stored
        }
        super.init(initial: initial)
    }

    private func resolveFallbackName() -> String {
        if let cachedFallbackName {
            return cachedFallbackName
        }
        let resolved = Host.current().localizedName ?? "This Mac"
        cachedFallbackName = resolved
        return resolved
    }

    package func setDeviceName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? resolveFallbackName() : trimmed
        guard resolved != state else { return }
        if trimmed.isEmpty {
            defaults.removeObject(forKey: Self.deviceNameKey)
        } else {
            defaults.set(trimmed, forKey: Self.deviceNameKey)
        }
        setState(resolved)
    }
}

/// Dish's own Text size preference on macOS (`Default` or `Large`, D-25).
@MainActor
package final class TextSizePreferenceStore: StateSource<TextSizeMode> {
    static let textSizeKey = "text_size"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: TextSizeMode.fromStorage(defaults.string(forKey: Self.textSizeKey)))
    }

    package func setTextSize(_ size: TextSizeMode) {
        guard size != state else { return }
        defaults.set(size.rawValue, forKey: Self.textSizeKey)
        setState(size)
    }
}

/// Which appearance the user chose.
@MainActor
package final class ThemePreferenceStore: StateSource<ThemeMode> {
    static let modeKey = "theme_mode"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: ThemeMode.fromStorage(defaults.string(forKey: Self.modeKey)))
    }

    package func setMode(_ mode: ThemeMode) {
        guard mode != state else { return }
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        setState(mode)
    }
}

/// Whether closing the window leaves Dish running behind the menu-bar item,
/// and whether the user has been told that it does.
package struct BackgroundPreferences: Equatable {
    package var runInBackground = true
    package var noticeShown = false

    package init(runInBackground: Bool = true, noticeShown: Bool = false) {
        self.runInBackground = runInBackground
        self.noticeShown = noticeShown
    }
}

@MainActor
package final class BackgroundPreferenceStore: StateSource<BackgroundPreferences> {
    static let runInBackgroundKey = "background_run_enabled"
    static let noticeShownKey = "background_notice_shown"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: BackgroundPreferences(
            runInBackground: defaults.object(forKey: Self.runInBackgroundKey) as? Bool ?? true,
            noticeShown: defaults.bool(forKey: Self.noticeShownKey)
        ))
    }

    package func setRunInBackground(_ enabled: Bool) {
        guard enabled != state.runInBackground else { return }
        defaults.set(enabled, forKey: Self.runInBackgroundKey)
        updateState { var next = $0
            next.runInBackground = enabled
            return next
        }
    }

    package func setNoticeShown(_ shown: Bool) {
        guard shown != state.noticeShown else { return }
        defaults.set(shown, forKey: Self.noticeShownKey)
        updateState { var next = $0
            next.noticeShown = shown
            return next
        }
    }
}

/// Whether Dish shows its live status item in the macOS menu bar (D-72).
@MainActor
package final class MenuBarPreferenceStore: StateSource<Bool> {
    static let showInMenuBarKey = "show_in_menu_bar"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: defaults.object(forKey: Self.showInMenuBarKey) as? Bool ?? true)
    }

    package func setShowInMenuBar(_ visible: Bool) {
        guard visible != state else { return }
        defaults.set(visible, forKey: Self.showInMenuBarKey)
        setState(visible)
    }
}

/// How far Dish may hold the machine awake while it streams.
@MainActor
package final class KeepAwakePreferenceStore: StateSource<KeepAwakePreferences> {
    static let modeKey = "keep_awake_mode"
    static let timeoutMinutesKey = "keep_awake_timeout_minutes"
    static let displayKey = "keep_awake_display"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedTimeout = defaults.object(forKey: Self.timeoutMinutesKey) as? Int ?? KeepAwakeLimits.defaultTimeoutMinutes
        super.init(initial: KeepAwakePreferences(
            mode: KeepAwakeMode.fromStorage(defaults.string(forKey: Self.modeKey)),
            idleTimeoutMinutes: KeepAwakeLimits.clampTimeoutMinutes(storedTimeout),
            keepDisplayAwake: defaults.bool(forKey: Self.displayKey)
        ))
    }

    package func setMode(_ mode: KeepAwakeMode) {
        guard mode != state.mode else { return }
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        updateState { var next = $0
            next.mode = mode
            return next
        }
    }

    package func setIdleTimeoutMinutes(_ minutes: Int) {
        let clamped = KeepAwakeLimits.clampTimeoutMinutes(minutes)
        guard clamped != state.idleTimeoutMinutes else { return }
        defaults.set(clamped, forKey: Self.timeoutMinutesKey)
        updateState { var next = $0
            next.idleTimeoutMinutes = clamped
            return next
        }
    }

    package func setKeepDisplayAwake(_ enabled: Bool) {
        guard enabled != state.keepDisplayAwake else { return }
        defaults.set(enabled, forKey: Self.displayKey)
        updateState { var next = $0
            next.keepDisplayAwake = enabled
            return next
        }
    }
}

/// The two reactive update preferences; the last-check stamp is imperative
/// bookkeeping that shares the store but not the published slice.
package struct UpdatePreferences: Equatable {
    package var checksEnabled = true
    /// The exact version the user muted; empty when none.
    package var skippedVersion = ""

    package init(checksEnabled: Bool = true, skippedVersion: String = "") {
        self.checksEnabled = checksEnabled
        self.skippedVersion = skippedVersion
    }
}

@MainActor
package final class UpdatePreferenceStore: StateSource<UpdatePreferences> {
    static let checksEnabledKey = "updates_check_enabled"
    static let skippedVersionKey = "updates_skipped_version"
    static let lastCheckKey = "updates_last_check_utc_ms"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: UpdatePreferences(
            checksEnabled: defaults.object(forKey: Self.checksEnabledKey) as? Bool ?? true,
            skippedVersion: defaults.string(forKey: Self.skippedVersionKey) ?? ""
        ))
    }

    package func setChecksEnabled(_ enabled: Bool) {
        guard enabled != state.checksEnabled else { return }
        defaults.set(enabled, forKey: Self.checksEnabledKey)
        updateState { var next = $0
            next.checksEnabled = enabled
            return next
        }
    }

    package func setSkippedVersion(_ version: String) {
        guard version != state.skippedVersion else { return }
        defaults.set(version, forKey: Self.skippedVersionKey)
        updateState { var next = $0
            next.skippedVersion = version
            return next
        }
    }

    /// Milliseconds since the Unix epoch of the last completed check; 0
    /// when none ever completed.
    package var lastCheckMs: Int64 {
        Int64(defaults.object(forKey: Self.lastCheckKey) as? Int ?? 0)
    }

    package func setLastCheckMs(_ ms: Int64) {
        defaults.set(Int(ms), forKey: Self.lastCheckKey)
    }
}

/// Each pad's dead zones under the desktops' keys: one `deadzone:<slotId>`
/// entry per pad tuned, in their `{"s":…,"t":…}` shape. A pad never tuned
/// reads the defaults, and a value that does not read is nothing stored.
@MainActor
package final class DeadzonePreferenceStore: StateSource<[String: DeadzoneSetting]> {
    static let keyPrefix = "deadzone:"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: Self.read(defaults))
    }

    package func zones(for slotId: String) -> DeadzoneSetting {
        state[slotId] ?? .defaults
    }

    package func setZones(_ zones: DeadzoneSetting, for slotId: String) {
        guard state[slotId] != zones else { return }
        defaults.set(zones.storedJson, forKey: Self.keyPrefix + slotId)
        updateState { var next = $0
            next[slotId] = zones
            return next
        }
    }

    package func reset(_ slotId: String) {
        defaults.removeObject(forKey: Self.keyPrefix + slotId)
        updateState { var next = $0
            next.removeValue(forKey: slotId)
            return next
        }
    }

    /// Twin-slot swaps carry dead-zone curves across input-path changes.
    package func migrate(from oldSlotId: String, to newSlotId: String) {
        guard oldSlotId != newSlotId, let carried = state[oldSlotId] else { return }
        defaults.removeObject(forKey: Self.keyPrefix + oldSlotId)
        defaults.set(carried.storedJson, forKey: Self.keyPrefix + newSlotId)
        updateState { current in
            var next = current
            next.removeValue(forKey: oldSlotId)
            next[newSlotId] = carried
            return next
        }
    }

    private static func read(_ defaults: UserDefaults) -> [String: DeadzoneSetting] {
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(keyPrefix) }
        var all: [String: DeadzoneSetting] = [:]
        for (key, value) in stored {
            let slotId = String(key.dropFirst(keyPrefix.count))
            all[slotId] = DeadzoneSetting(storedJson: value as? String)
        }
        return all
    }
}

/// Each model's input path under the fleet's `usb_path_choices` key: one
/// dictionary of "vvvv:pppp" to "standard" or "direct", the desktops'
/// `UsbPathPreferenceStore` shape. A value that does not read (one a newer
/// build wrote) is no choice, so a downgrade never guesses.
@MainActor
package final class UsbPathChoiceStore: StateSource<[String: InputSource]> {
    static let choicesKey = "usb_path_choices"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: Self.read(defaults))
    }

    package func choice(vendorId: UInt16, productId: UInt16) -> InputSource? {
        state[usbPathKey(vendorId: vendorId, productId: productId)]
    }

    package func setChoice(_ source: InputSource, vendorId: UInt16, productId: UInt16) {
        let key = usbPathKey(vendorId: vendorId, productId: productId)
        guard state[key] != source else { return }
        var next = state
        next[key] = source
        defaults.set(next.mapValues(\.rawValue), forKey: Self.choicesKey)
        setState(next)
    }

    private static func read(_ defaults: UserDefaults) -> [String: InputSource] {
        let stored = defaults.dictionary(forKey: choicesKey) ?? [:]
        return stored.compactMapValues { InputSource.fromStorage($0 as? String) }
    }
}

/// Each generic pad model's remap under the fleet's `joystick_remaps` key:
/// one dictionary of "vvvv:pppp" to the desktops' `JoystickRemapStore`
/// fields (`lsx`, `btn`, `hat`, …, with the entry's own key as `vk`). A
/// field that does not read keeps its default, and a value that is not a
/// dictionary is no remap, so a newer build's entry never breaks this one.
@MainActor
package final class JoystickRemapStore: StateSource<[String: JoystickRemap]> {
    static let remapsKey = "joystick_remaps"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(initial: Self.read(defaults))
    }

    package func remap(vendorId: UInt16, productId: UInt16) -> JoystickRemap? {
        state[usbPathKey(vendorId: vendorId, productId: productId)]
    }

    package func setRemap(_ remap: JoystickRemap, vendorId: UInt16, productId: UInt16) {
        let key = usbPathKey(vendorId: vendorId, productId: productId)
        guard state[key] != remap else { return }
        var next = state
        next[key] = remap
        write(next)
    }

    package func clearRemap(vendorId: UInt16, productId: UInt16) {
        let key = usbPathKey(vendorId: vendorId, productId: productId)
        guard state[key] != nil else { return }
        var next = state
        next.removeValue(forKey: key)
        write(next)
    }

    private func write(_ remaps: [String: JoystickRemap]) {
        let stored = Dictionary(uniqueKeysWithValues: remaps.map { key, remap in (key, Self.entry(key, remap)) })
        defaults.set(stored, forKey: Self.remapsKey)
        setState(remaps)
    }

    private static func entry(_ key: String, _ remap: JoystickRemap) -> [String: Any] {
        remapFields(remap).merging([RemapField.key: key]) { field, _ in field }
    }

    private static func read(_ defaults: UserDefaults) -> [String: JoystickRemap] {
        let stored = defaults.dictionary(forKey: remapsKey) ?? [:]
        return stored.compactMapValues { ($0 as? [String: Any]).map(remap(fields:)) }
    }
}

/// The first-run flags: whether the welcome was skipped or finished (the
/// desktops' key), and whether the scan that raises macOS's Local Network
/// prompt has run once after being explained (Android's key). Plain reads
/// over the defaults, so the window and the engine read one truth.
package struct OnboardingPreferenceStore {
    static let welcomeCompletedKey = "onboarding_welcome_completed"
    static let localNetworkPrimedKey = "local_network_primed"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    package var welcomeCompleted: Bool {
        defaults.bool(forKey: Self.welcomeCompletedKey)
    }

    package var localNetworkPrimed: Bool {
        defaults.bool(forKey: Self.localNetworkPrimedKey)
    }

    package func markWelcomeComplete() {
        defaults.set(true, forKey: Self.welcomeCompletedKey)
    }

    package func markLocalNetworkPrimed() {
        defaults.set(true, forKey: Self.localNetworkPrimedKey)
    }

    /// The welcome comes back on the next launch, as the siblings' tests reset it.
    package func resetWelcome() {
        defaults.removeObject(forKey: Self.welcomeCompletedKey)
    }
}

/// Persists the opt-in D-96 / D-101 Play Telemetry HUD preference (`Off | Compact | Full`,
/// backwards-compatible with `play_telemetry_hud_enabled`).
@MainActor
package final class PlayTelemetryPreferenceStore: StateSource<Bool> {
    static let enabledKey = "play_telemetry_hud_enabled"
    static let modeKey = "play_telemetry_hud_mode"

    private let defaults: UserDefaults
    package private(set) var mode: PlayTelemetryHudMode

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let initialMode: PlayTelemetryHudMode = if let raw = defaults.string(forKey: Self.modeKey),
                                                   let parsed = PlayTelemetryHudMode(rawValue: raw)
        {
            parsed
        } else {
            defaults.bool(forKey: Self.enabledKey) ? .compact : .off
        }
        mode = initialMode
        super.init(initial: initialMode.isVisible)
    }

    package func setEnabled(_ enabled: Bool) {
        setMode(enabled ? (mode == .off ? .compact : mode) : .off)
    }

    package func setMode(_ nextMode: PlayTelemetryHudMode) {
        let changed = nextMode != mode || nextMode.isVisible != state
        guard changed else { return }
        mode = nextMode
        defaults.set(nextMode.rawValue, forKey: Self.modeKey)
        defaults.set(nextMode.isVisible, forKey: Self.enabledKey)
        setState(nextMode.isVisible)
    }

    package func cycleMode() {
        setMode(mode.next)
    }
}

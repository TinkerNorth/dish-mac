// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The preference stores the composition root owns, one per fleet key,
/// over one defaults suite: built together so the root's init stays a list
/// of what it wires rather than of what it stores.
struct AppPreferenceStores {
    let device: DevicePreferenceStore
    let textSize: TextSizePreferenceStore
    let settings: FeatureSettings
    let theme: ThemePreferenceStore
    let background: BackgroundPreferenceStore
    let menuBar: MenuBarPreferenceStore
    let keepAwake: KeepAwakePreferenceStore
    let updates: UpdatePreferenceStore
    let slots: SlotPreferenceStore
    let deadzones: DeadzonePreferenceStore
    let usbPaths: UsbPathChoiceStore
    let remaps: JoystickRemapStore
    let controllerDb: ControllerDbPreferenceStore
    let playTelemetry: PlayTelemetryPreferenceStore
    let globalStream: GlobalStreamSettingsStore

    @MainActor
    init(defaults: UserDefaults) {
        device = DevicePreferenceStore(defaults: defaults)
        textSize = TextSizePreferenceStore(defaults: defaults)
        settings = FeatureSettings(defaults: defaults)
        theme = ThemePreferenceStore(defaults: defaults)
        background = BackgroundPreferenceStore(defaults: defaults)
        menuBar = MenuBarPreferenceStore(defaults: defaults)
        keepAwake = KeepAwakePreferenceStore(defaults: defaults)
        updates = UpdatePreferenceStore(defaults: defaults)
        slots = SlotPreferenceStore(defaults: defaults)
        deadzones = DeadzonePreferenceStore(defaults: defaults)
        usbPaths = UsbPathChoiceStore(defaults: defaults)
        remaps = JoystickRemapStore(defaults: defaults)
        controllerDb = ControllerDbPreferenceStore(defaults: defaults)
        playTelemetry = PlayTelemetryPreferenceStore(defaults: defaults)
        globalStream = GlobalStreamSettingsStore(defaults: defaults)
    }
}

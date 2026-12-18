// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// The preferences Settings draws beyond the global switches (which the
/// controller pages read too, as `ShellFacts.forwarding`): each store's
/// state, mirrored so a page reads one published value.
package struct PreferenceFacts: Equatable {
    package var deviceName = Host.current().localizedName ?? "This Mac"
    package var theme = ThemeMode.system
    package var textSize = TextSizeMode.default
    package var lightbar = LightbarMode.followGame
    package var runInBackground = true
    package var showInMenuBar = true
    package var loginItemStatus = LoginItemStatus.notRegistered
    package var keepAwake = KeepAwakePreferences()
    package var crashReportsShared = CrashUploadPolicy.defaultEnabled
    /// This build carries a reporting address, so the switch can send.
    package var crashUploadPossible = false
    package var updateChecksEnabled = true

    package init(
        deviceName: String = Host.current().localizedName ?? "This Mac",
        theme: ThemeMode = .system,
        textSize: TextSizeMode = .default,
        showInMenuBar: Bool = true,
        loginItemStatus: LoginItemStatus = .notRegistered,
        keepAwake: KeepAwakePreferences = KeepAwakePreferences(),
        crashReportsShared: Bool = CrashUploadPolicy.defaultEnabled,
        crashUploadPossible: Bool = false
    ) {
        self.deviceName = deviceName
        self.theme = theme
        self.textSize = textSize
        self.showInMenuBar = showInMenuBar
        self.loginItemStatus = loginItemStatus
        self.keepAwake = keepAwake
        self.crashReportsShared = crashReportsShared
        self.crashUploadPossible = crashUploadPossible
    }
}

/// Settings' intents: every store setter a page may reach, and the update
/// check's two actions. A page never holds a store.
package extension AppModel {

    func setDeviceName(_ name: String) {
        device.setDeviceName(name)
        wifi.deviceName = device.state
    }

    func setTextSize(_ size: TextSizeMode) {
        textSize.setTextSize(size)
    }

    func makeTextBigger() {
        textSize.setTextSize(.large)
    }

    func makeTextSmaller() {
        textSize.setTextSize(.default)
    }

    func setThemeMode(_ mode: ThemeMode) {
        theme.setMode(mode)
    }

    func setRumbleForwarded(_ on: Bool) {
        settings.rumbleEnabled = on
    }

    func setTouchpadForwarded(_ on: Bool) {
        settings.touchpadEnabled = on
    }

    func setMotionForwarded(_ on: Bool) {
        settings.motionEnabled = on
    }

    func setLightbarMode(_ mode: LightbarMode) {
        settings.lightbarMode = mode
    }

    func setRunInBackground(_ on: Bool) {
        background.setRunInBackground(on)
    }

    func setShowInMenuBar(_ on: Bool) {
        menuBar.setShowInMenuBar(on)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        preferenceFacts.loginItemStatus = loginItem.setEnabled(enabled)
    }

    func refreshLoginItemStatus() {
        let current = loginItem.status
        if preferenceFacts.loginItemStatus != current {
            preferenceFacts.loginItemStatus = current
        }
    }

    func setKeepAwakeMode(_ mode: KeepAwakeMode) {
        keepAwake.setMode(mode)
    }

    func setIdleTimeoutMinutes(_ minutes: Int) {
        keepAwake.setIdleTimeoutMinutes(minutes)
    }

    func setKeepDisplayAwake(_ on: Bool) {
        keepAwake.setKeepDisplayAwake(on)
    }

    func setCrashReportsShared(_ on: Bool) {
        crashReporting.setEnabled(on)
    }

    func setUpdateChecksEnabled(_ on: Bool) {
        updatePreferences.setChecksEnabled(on)
    }

    /// Rate-limited by the checker, so a held-down button cannot hammer the permalink.
    func checkForUpdatesNow() {
        updates.checkNow()
    }

    /// Mutes the offered version until the manifest offers a newer one.
    func skipAvailableUpdate() {
        updates.skipAvailableVersion()
    }
}

extension AppModel {

    func observePreferences() {
        shellFacts.preferences.crashUploadPossible = crashReporting.uploadPossible
        observePreferenceStores()
        settings.changes
            .prepend(())
            .sink { [weak self] in self?.refreshLightbar() }
            .store(in: &cancellables)
        updates.clock.statePublisher
            .sink { [weak self] time in self?.shellFacts.updateClock = time }
            .store(in: &cancellables)
    }

    private func observePreferenceStores() {
        device.statePublisher
            .sink { [weak self] name in
                self?.shellFacts.preferences.deviceName = name
                self?.wifi.deviceName = name
            }
            .store(in: &cancellables)
        textSize.statePublisher
            .sink { [weak self] size in self?.shellFacts.preferences.textSize = size }
            .store(in: &cancellables)
        theme.statePublisher
            .sink { [weak self] mode in self?.shellFacts.preferences.theme = mode }
            .store(in: &cancellables)
        background.statePublisher
            .sink { [weak self] state in self?.shellFacts.preferences.runInBackground = state.runInBackground }
            .store(in: &cancellables)
        menuBar.statePublisher
            .sink { [weak self] visible in self?.shellFacts.preferences.showInMenuBar = visible }
            .store(in: &cancellables)
        keepAwake.statePublisher
            .sink { [weak self] state in self?.shellFacts.preferences.keepAwake = state }
            .store(in: &cancellables)
        crashReporting.statePublisher
            .sink { [weak self] shared in self?.shellFacts.preferences.crashReportsShared = shared }
            .store(in: &cancellables)
        updatePreferences.statePublisher
            .sink { [weak self] state in self?.shellFacts.preferences.updateChecksEnabled = state.checksEnabled }
            .store(in: &cancellables)
    }

    private func refreshLightbar() {
        shellFacts.preferences.lightbar = settings.lightbarMode
    }
}

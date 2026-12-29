// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Section 1: This device (D-72).
struct ThisDeviceSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.thisDeviceSection) {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(words.deviceNameLabel)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                TextField(
                    words.deviceNameLabel,
                    text: Binding(get: { state.deviceName }, set: { settingsStore.apply(.deviceName($0)) })
                )
                .textFieldStyle(.roundedBorder)
                .dishFont(.detail)
                Text(words.deviceNameDetail)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            .settingsCard()
        }
    }
}

/// Section 2: Appearance — Theme + Mac Text size (D-25, D-72).
struct AppearanceSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.appearanceSection) {
            PickerRow(title: words.theme, detail: words.themeDetail) {
                Picker("", selection: Binding(get: { state.theme }, set: { settingsStore.apply(.themeMode($0)) })) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        Text(themeModeText(mode)).tag(mode)
                    }
                }
            }
            PickerRow(title: words.textSizeLabel, detail: words.shortcutTextSize) {
                Picker("", selection: Binding(get: { state.textSize }, set: { settingsStore.apply(.textSize($0)) })) {
                    ForEach(TextSizeMode.allCases, id: \.self) { size in
                        Text(textSizeModeText(size)).tag(size)
                    }
                }
            }
        }
    }
}

/// Global Streaming defaults section (D-103): Auto (Max display) by default.
struct StreamingSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.streamingSection) {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Text(state.streaming.sectionTitle)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                StreamQuickSettingsForm(
                    visual: state.streaming,
                    onChange: { settingsStore.apply(.globalStreamSettings($0)) },
                    onReset: { settingsStore.apply(.resetGlobalStreamSettings) }
                )
            }
            .settingsCard()
        }
    }
}

/// Section 3: Forwarded features — all 4 canonical D-4 switches (Motion, Rumble, Touchpad, Light bar).
struct ForwardedFeaturesSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.forwardedFeaturesSection) {
            ToggleRow(
                title: words.motionGyro,
                detail: words.motionDetail,
                isOn: Binding(get: { state.motion }, set: { settingsStore.apply(.motionForwarded($0)) })
            )
            ToggleRow(
                title: words.rumble,
                detail: words.rumbleDetail,
                isOn: Binding(get: { state.rumble }, set: { settingsStore.apply(.rumbleForwarded($0)) })
            )
            ToggleRow(
                title: words.touchpad,
                detail: words.touchpadDetail,
                isOn: Binding(get: { state.touchpad }, set: { settingsStore.apply(.touchpadForwarded($0)) })
            )
            PickerRow(title: words.lightBar, detail: words.lightbarDetail) {
                Picker("", selection: Binding(get: { state.lightbar }, set: { settingsStore.apply(.lightbarMode($0)) })) {
                    ForEach(LightbarMode.allCases) { mode in
                        Text(lightbarModeText(mode)).tag(mode)
                    }
                }
            }
            SettingsFootnote(text: words.featuresFootnote)
        }
    }
}

/// Section 4: Power and screen — keep-awake, close-to-background, Launch at Login, clamshell honesty callout (D-69, D-72).
struct PowerAndScreenSection: View {
    @Environment(SettingsStore.self) var settingsStore
    @Environment(\.openLoginItems) private var openLoginItems
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.powerAndScreenSection) {
            PickerRow(title: words.keepComputerAwake, detail: words.keepAwakeDetail) {
                Picker("", selection: Binding(get: { state.keepAwake.mode }, set: { settingsStore.apply(.keepAwakeMode($0)) })) {
                    ForEach(KeepAwakeMode.allCases, id: \.self) { mode in
                        Text(keepAwakeModeText(mode)).tag(mode)
                    }
                }
            }
            if state.showsIdleTimeout {
                StepperRow(
                    title: words.letGoAfterStillness,
                    value: Binding(
                        get: { state.keepAwake.idleTimeoutMinutes },
                        set: { settingsStore.apply(.idleTimeoutMinutes($0)) }
                    ),
                    range: KeepAwakeLimits.minTimeoutMinutes ... KeepAwakeLimits.maxTimeoutMinutes,
                    label: { idleTimeoutText($0) }
                )
            }
            if state.showsDisplayAwake {
                ToggleRow(
                    title: words.keepDisplayAwake,
                    detail: words.keepDisplayAwakeDetail,
                    isOn: Binding(get: { state.keepAwake.keepDisplayAwake }, set: { settingsStore.apply(.keepDisplayAwake($0)) })
                )
            }
            ToggleRow(
                title: words.keepRunningInBackground,
                detail: words.keepRunningDetail,
                isOn: Binding(get: { state.runInBackground }, set: { settingsStore.apply(.runInBackground($0)) })
            )
            ToggleRow(
                title: words.startDishAtLogin,
                detail: words.startDishAtLoginDetail,
                isOn: Binding(get: { state.launchAtLogin }, set: { settingsStore.apply(.launchAtLogin($0)) })
            )
            if state.launchAtLoginNeedsApproval {
                VStack(alignment: .leading, spacing: DishSpace.s3) {
                    Text(words.loginItemApprovalNeeded)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(words.openLoginItems, action: openLoginItems.open)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                .settingsCard()
            }
            SettingsFootnote(text: words.macClamshellHonestyCallout)
        }
    }
}

/// Section 5: Platform and input (D-72).
struct PlatformAndInputSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.platformAndInputSection) {
            ToggleRow(
                title: words.showInMenuBar,
                detail: words.showInMenuBarDetail,
                isOn: Binding(get: { state.showInMenuBar }, set: { settingsStore.apply(.showInMenuBar($0)) })
            )
            if state.showsHiddenMenuBarBackgroundNote {
                SettingsFootnote(text: words.menuBarHiddenWhileBackgroundNote)
            }
            SettingsFootnote(text: words.platformAndInputNote)
                .settingsCard()
        }
    }
}

/// Section 6: Updates and controller database (D-72, D-79).
struct UpdatesAndControllerDbSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.updatesAndControllerDbSection) {
            UpdateStatusRow(
                state: state.update,
                check: { settingsStore.apply(.checkForUpdatesNow) },
                skip: { settingsStore.apply(.skipAvailableUpdate) }
            )
            ToggleRow(
                title: words.checkForUpdatesAutomatically,
                detail: words.checkForUpdatesDetail,
                isOn: Binding(get: { state.updateChecksEnabled }, set: { settingsStore.apply(.updateChecksEnabled($0)) })
            )
            SettingsFootnote(text: words.updatePrivacyFootnote)
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Text(state.controllerDb.version)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
                Text(state.controllerDb.lastCheck)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Button(words.checkNow) { settingsStore.apply(.checkControllerUpdatesNow) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .disabled(!state.controllerDb.canCheck)
            }
            .settingsCard()
            ToggleRow(
                title: words.checkForControllerUpdatesAutomatically,
                detail: words.controllerUpdatesDetail,
                isOn: Binding(get: { state.controllerDb.checksEnabled }, set: { settingsStore.apply(.controllerUpdatesEnabled($0)) })
            )
        }
    }
}

/// Section 7: Setup and help — re-run Setup, keyboard shortcuts reference, Help & FAQ (D-63, D-72).
struct SetupAndHelpSection: View {
    let state: SettingsPageState
    let openSetup: () -> Void
    let push: (Page) -> Void
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.setupAndHelpSection) {
            ActionRow(title: words.setUpDish, detail: words.setUpDishDetail, systemImage: "chevron.right", action: openSetup)
            ActionRow(title: words.helpAndFaq, detail: words.helpDetail, systemImage: "chevron.right") {
                push(.help)
            }
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                Text(words.keyboardShortcutsTitle)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                ForEach(state.shortcuts) { row in
                    HStack {
                        Text(row.label)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                        Spacer(minLength: DishSpace.s4)
                        Text(row.keys)
                            .dishFont(.monoDetail, tabular: true)
                            .foregroundColor(DishTheme.onSurface)
                    }
                }
            }
            .settingsCard()
        }
    }
}

/// Section 8: Diagnostics and support — opt-in crash reporting defaulting OFF + CrashReportPage (D-72, D-79).
struct DiagnosticsAndSupportSection: View {
    @Environment(SettingsStore.self) var settingsStore
    let state: SettingsPageState
    let push: (Page) -> Void
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.diagnosticsAndSupportSection) {
            ActionRow(title: words.diagnosticsEllipsis, detail: words.diagnosticsDetail, systemImage: "chevron.right") {
                push(.diagnostics)
            }
            ToggleRow(
                title: words.shareCrashReports,
                detail: words.crashReportingOptInDisclosure,
                isOn: Binding(get: { state.crashReportsShared }, set: { settingsStore.apply(.crashReportsShared($0)) })
            )
            if state.showsUploadImpossible {
                SettingsFootnote(text: words.crashUploadImpossible)
            }
            if state.showsCrashReport {
                ActionRow(title: words.crashReport, detail: words.crashLogLeft, systemImage: "exclamationmark.triangle") {
                    push(.crashReport)
                }
            }
        }
    }
}

/// Section 9: About and Support Dish — Support Dish positioned LAST (D-63, D-72).
struct AboutAndSupportDishSection: View {
    let state: SettingsPageState
    let push: (Page) -> Void
    private let words = L10n.app

    var body: some View {
        SettingsSection(title: words.aboutAndSupportDishSection) {
            Text(state.aboutLine)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            LinkRow(title: words.privacyPolicy, detail: "", destination: DishLinks.privacy)
            ActionRow(title: words.openSourceLicenses, detail: words.licensesSubtitle, systemImage: "chevron.right") {
                push(.licenses)
            }
            ActionRow(title: words.supportDish, detail: words.supportDetail, systemImage: "chevron.right") {
                push(.support)
            }
        }
    }
}

/// The places Settings, Support Dish and the Connections pages link to.
enum DishLinks {
    static let privacy = "https://github.com/TinkerNorth/dish-mac/blob/main/PRIVACY.md"
    static let sponsors = "https://github.com/sponsors/TinkerNorth"
    static let koFi = "https://ko-fi.com/tinkernorth"
    static let buyMeACoffee = "https://buymeacoffee.com/tinkernorth"
    static let satellite = "https://dish.tinkernorth.com/downloads/satellite"
    static let github = "https://github.com/TinkerNorth"
    static let localNetworkSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
    static let inputMonitoringSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
}

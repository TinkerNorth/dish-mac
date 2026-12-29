// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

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
    package var crashUploadPossible = false
    package var updateChecksEnabled = true
    package var globalStreamSettings = StreamQuickSettings()

    package init(
        deviceName: String = Host.current().localizedName ?? "This Mac",
        theme: ThemeMode = .system,
        textSize: TextSizeMode = .default,
        showInMenuBar: Bool = true,
        loginItemStatus: LoginItemStatus = .notRegistered,
        keepAwake: KeepAwakePreferences = KeepAwakePreferences(),
        crashReportsShared: Bool = CrashUploadPolicy.defaultEnabled,
        crashUploadPossible: Bool = false,
        globalStreamSettings: StreamQuickSettings = StreamQuickSettings()
    ) {
        self.deviceName = deviceName
        self.theme = theme
        self.textSize = textSize
        self.showInMenuBar = showInMenuBar
        self.loginItemStatus = loginItemStatus
        self.keepAwake = keepAwake
        self.crashReportsShared = crashReportsShared
        self.crashUploadPossible = crashUploadPossible
        self.globalStreamSettings = globalStreamSettings
    }
}

/// The full shell snapshot read by engine diagnostics and tests; views read scoped slices.
package struct ShellFacts: Equatable {
    package var wake = WakeState()
    package var update = UpdateStatus()
    package var updateClock = UpdateCheckTime()
    package var preferences = PreferenceFacts()
    package var crashLogPresent = false
    package var crashLogText = ""
    package var diagnostics = DiagnosticsSnapshot()
    package var diagnosticsEvents: [DiagnosticsEvent] = []
    package var inspection = InputInspection.disarmed
    package var connections = ConnectionsFacts()
    package var forwarding = ForwardingFlags()
    package var deadzones: [String: DeadzoneSetting] = [:]
    package var telemetry = InputTelemetry()
    package var binding = BindingFacts()
    package var setup: SetupWizardState?
    package var controllerRegistering = false
    package var inputPaths: [String: SlotInputPath] = [:]
    package var directOffers: [DirectOffer] = []
    package var buttonCheck: ButtonCheckFacts?
    package var supportCapture: SupportCaptureFacts?
    package var controllerDb = ControllerDbStatus()
    package var outcomes = PadOutcomes()
    package var benchRuns: [String: FeedbackTest] = [:]
    package var reportPreparation = ReportPreparationState.idle

    package init(wake: WakeState = WakeState(), update: UpdateStatus = UpdateStatus(), crashLogPresent: Bool = false) {
        self.wake = wake
        self.update = update
        self.crashLogPresent = crashLogPresent
    }
}

/// Narrow slice for the shell chrome (rail badge, header pill, text size, licenses).
package struct ShellChromeFacts: Equatable {
    package var wake = WakeState()
    package var update = UpdateStatus()
    package var preferences = PreferenceFacts()
    package var controllerRegistering = false

    package init(
        wake: WakeState = WakeState(),
        update: UpdateStatus = UpdateStatus(),
        preferences: PreferenceFacts = PreferenceFacts(),
        controllerRegistering: Bool = false
    ) {
        self.wake = wake
        self.update = update
        self.preferences = preferences
        self.controllerRegistering = controllerRegistering
    }
}

/// Narrow slice for Home and Controllers surfaces.
package struct ControllerSurfaceFacts: Equatable {
    package var telemetry = InputTelemetry()
    package var forwarding = ForwardingFlags()
    package var inputPaths: [String: SlotInputPath] = [:]
    package var directOffers: [DirectOffer] = []
    package var controllerRegistering = false
    package var wake = WakeState()

    package init(
        telemetry: InputTelemetry = InputTelemetry(),
        forwarding: ForwardingFlags = ForwardingFlags(),
        inputPaths: [String: SlotInputPath] = [:],
        directOffers: [DirectOffer] = [],
        controllerRegistering: Bool = false,
        wake: WakeState = WakeState()
    ) {
        self.telemetry = telemetry
        self.forwarding = forwarding
        self.inputPaths = inputPaths
        self.directOffers = directOffers
        self.controllerRegistering = controllerRegistering
        self.wake = wake
    }
}

/// Narrow slice for Controller detail & unified binding view.
package struct BindingPageFacts: Equatable {
    package var binding = BindingFacts()
    package var forwarding = ForwardingFlags()
    package var inputPaths: [String: SlotInputPath] = [:]
    package var directOffers: [DirectOffer] = []
    package var controllerRegistering = false
    package var deadzones: [String: DeadzoneSetting] = [:]
    package var slotAliases: [String: String] = [:]
    package var lastUsedEmulateTypes: [SlotKey: Int] = [:]

    package init(
        binding: BindingFacts = BindingFacts(),
        forwarding: ForwardingFlags = ForwardingFlags(),
        inputPaths: [String: SlotInputPath] = [:],
        directOffers: [DirectOffer] = [],
        controllerRegistering: Bool = false,
        deadzones: [String: DeadzoneSetting] = [:],
        slotAliases: [String: String] = [:],
        lastUsedEmulateTypes: [SlotKey: Int] = [:]
    ) {
        self.binding = binding
        self.forwarding = forwarding
        self.inputPaths = inputPaths
        self.directOffers = directOffers
        self.controllerRegistering = controllerRegistering
        self.deadzones = deadzones
        self.slotAliases = slotAliases
        self.lastUsedEmulateTypes = lastUsedEmulateTypes
    }

    package func resolveSlotId(_ slotId: String, slots: [ControllerSlot]) -> String {
        if slots.contains(where: { $0.id == slotId }) {
            return slotId
        }
        var current = slotId
        var seen: Set = [current]
        while let next = slotAliases[current], seen.insert(next).inserted {
            current = next
            if slots.contains(where: { $0.id == current }) {
                return current
            }
        }
        return current
    }
}

/// Narrow slice for the Settings page (D-72 + D-103 Streaming defaults).
package struct SettingsPageFacts: Equatable {
    package var preferences = PreferenceFacts()
    package var forwarding = ForwardingFlags()
    package var update = UpdateStatus()
    package var updateClock = UpdateCheckTime()
    package var crashLogPresent = false
    package var controllerDb = ControllerDbStatus()
    package var wake = WakeState()
    package var displayMetrics = ScreenDisplayMetrics()

    package init(
        preferences: PreferenceFacts = PreferenceFacts(),
        forwarding: ForwardingFlags = ForwardingFlags(),
        update: UpdateStatus = UpdateStatus(),
        updateClock: UpdateCheckTime = UpdateCheckTime(),
        crashLogPresent: Bool = false,
        controllerDb: ControllerDbStatus = ControllerDbStatus(),
        wake: WakeState = WakeState(),
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics()
    ) {
        self.preferences = preferences
        self.forwarding = forwarding
        self.update = update
        self.updateClock = updateClock
        self.crashLogPresent = crashLogPresent
        self.controllerDb = controllerDb
        self.wake = wake
        self.displayMetrics = displayMetrics
    }
}

/// Narrow slice for the Setup wizard.
package struct SetupPageFacts: Equatable {
    package var setup: SetupWizardState?
    package var connections = ConnectionsFacts()
    package var binding = BindingFacts()
    package var forwarding = ForwardingFlags()

    package init(
        setup: SetupWizardState? = nil,
        connections: ConnectionsFacts = ConnectionsFacts(),
        binding: BindingFacts = BindingFacts(),
        forwarding: ForwardingFlags = ForwardingFlags()
    ) {
        self.setup = setup
        self.connections = connections
        self.binding = binding
        self.forwarding = forwarding
    }
}

/// Narrow slice for the Inspector page.
package struct InspectorPageFacts: Equatable {
    package var inspection = InputInspection.disarmed
    package var inputPaths: [String: SlotInputPath] = [:]
    package var outcomes = PadOutcomes()
    package var benchRuns: [String: FeedbackTest] = [:]

    package init(
        inspection: InputInspection = .disarmed,
        inputPaths: [String: SlotInputPath] = [:],
        outcomes: PadOutcomes = PadOutcomes(),
        benchRuns: [String: FeedbackTest] = [:]
    ) {
        self.inspection = inspection
        self.inputPaths = inputPaths
        self.outcomes = outcomes
        self.benchRuns = benchRuns
    }
}

/// Narrow slice for the Crash report page.
package struct CrashReportFacts: Equatable {
    package var crashLogPresent = false
    package var crashLogText = ""
    package var appVersion = ""

    package init(crashLogPresent: Bool = false, crashLogText: String = "", appVersion: String = "") {
        self.crashLogPresent = crashLogPresent
        self.crashLogText = crashLogText
        self.appVersion = appVersion
    }
}

/// Narrow slice for the Support report page.
package struct SupportReportFacts: Equatable {
    package var diagnostics = DiagnosticsSnapshot()
    package var diagnosticsEvents: [DiagnosticsEvent] = []
    package var update = UpdateStatus()
    package var controllerDb = ControllerDbStatus()
    package var reportPreparation = ReportPreparationState.idle

    package init(
        diagnostics: DiagnosticsSnapshot = DiagnosticsSnapshot(),
        diagnosticsEvents: [DiagnosticsEvent] = [],
        update: UpdateStatus = UpdateStatus(),
        controllerDb: ControllerDbStatus = ControllerDbStatus(),
        reportPreparation: ReportPreparationState = .idle
    ) {
        self.diagnostics = diagnostics
        self.diagnosticsEvents = diagnosticsEvents
        self.update = update
        self.controllerDb = controllerDb
        self.reportPreparation = reportPreparation
    }
}

/// What the diagnostics mail subject line names; the app words it.
package struct DiagnosticsMailFacts: Equatable {
    package let version: String
    package let model: String

    package init(version: String, model: String) {
        self.version = version
        self.model = model
    }
}

/// A page whose being on screen starts or stops work in the engine.
package enum ObservedPage: Equatable {
    case diagnostics
    case inspector(slotId: String)
    case settings
    case crashReport
    case connections
    case home
    case controllers
    case controller(slotId: String)
    case editBinding(slotId: String, preselectedConnectionId: String?)
    case configureBinding(slotId: String)
    case setup(seedSlotId: String?)
    case checkButtons(slotId: String)
    case helpSupport(deviceKey: String)
    case supportReport
}

/// The bundle's `app` block for this client.
enum BundleIdentity {
    static let appName = "dish-mac"
    static let flavor = "github"
}

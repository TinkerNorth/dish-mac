// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation

/// The full shell snapshot read by `DiagnosticsPage` (and tests). Every other
/// view reads its own narrow `*Facts` slice so `@Observable` tracks only what
/// that view displays.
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
        var seen: Set<String> = [current]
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

package extension AppModel {

    /// Combined snapshot of every slice for engine diagnostics / tests; views read scoped slices.
    var shellFacts: ShellFacts {
        get { buildShellFacts() }
        set { applyShellFacts(newValue) }
    }

    /// Resolves any retired twin slot ID to the controller's live visible slot ID.
    func resolveCurrentSlotId(_ slotId: String) -> String {
        if slots.contains(where: { $0.id == slotId }) || input.slot(id: slotId) != nil {
            return slotId
        }
        var current = slotId
        var seen: Set<String> = [current]
        while let next = slotAliases[current], seen.insert(next).inserted {
            current = next
            if slots.contains(where: { $0.id == current }) || input.slot(id: current) != nil {
                return current
            }
        }
        return current
    }

    var shellChromeFacts: ShellChromeFacts {
        ShellChromeFacts(
            wake: wakeFacts,
            update: updateFacts,
            preferences: preferenceFacts,
            controllerRegistering: controllerRegistering
        )
    }

    /// Scroll-safe grid facts isolated from 4 Hz `telemetryFacts` and 1 Hz raw-rate jitter.
    var controllerGridFacts: ControllerSurfaceFacts {
        ControllerSurfaceFacts(
            telemetry: InputTelemetry(),
            forwarding: forwardingFacts,
            inputPaths: inputPathGridFacts,
            directOffers: directOfferFacts,
            controllerRegistering: controllerRegistering,
            wake: wakeFacts
        )
    }

    var controllerSurfaceFacts: ControllerSurfaceFacts {
        ControllerSurfaceFacts(
            telemetry: telemetryFacts,
            forwarding: forwardingFacts,
            inputPaths: inputPathFacts,
            directOffers: directOfferFacts,
            controllerRegistering: controllerRegistering,
            wake: wakeFacts
        )
    }

    var bindingPageFacts: BindingPageFacts {
        BindingPageFacts(
            binding: bindingFacts,
            forwarding: forwardingFacts,
            inputPaths: inputPathGridFacts,
            directOffers: directOfferFacts,
            controllerRegistering: controllerRegistering,
            deadzones: deadzoneFacts,
            slotAliases: slotAliases,
            lastUsedEmulateTypes: lastUsedEmulateTypes
        )
    }

    var settingsPageFacts: SettingsPageFacts {
        SettingsPageFacts(
            preferences: preferenceFacts,
            forwarding: forwardingFacts,
            update: updateFacts,
            updateClock: updateClockFacts,
            crashLogPresent: crashLogPresent,
            controllerDb: controllerDbFacts,
            wake: wakeFacts,
            displayMetrics: displayMetrics
        )
    }

    var setupPageFacts: SetupPageFacts {
        SetupPageFacts(setup: setupFacts, connections: connectionsFacts, binding: bindingFacts, forwarding: forwardingFacts)
    }

    var inspectorPageFacts: InspectorPageFacts {
        InspectorPageFacts(
            inspection: inspectionFacts,
            inputPaths: inputPathFacts,
            outcomes: outcomeFacts,
            benchRuns: benchRunFacts
        )
    }

    var crashReportFacts: CrashReportFacts {
        CrashReportFacts(crashLogPresent: crashLogPresent, crashLogText: crashLogText, appVersion: updateFacts.currentVersion)
    }

    var supportReportFacts: SupportReportFacts {
        SupportReportFacts(
            diagnostics: diagnosticsSnapshot,
            diagnosticsEvents: diagnosticsEvents,
            update: updateFacts,
            controllerDb: controllerDbFacts,
            reportPreparation: reportPreparationFacts
        )
    }

    /// True when at least one bound controller is live on a connected/unstable link.
    var hasLiveStream: Bool {
        slots.contains { slot in
            guard let id = slot.boundConnectionId, let conn = connections.first(where: { $0.id == id }) else { return false }
            return conn.live == .connected || conn.live == .unstable
        }
    }

    /// Stop all active streaming sessions across Satellite and Moonlight (MenuBarExtra / Quit).
    func stopAllStreaming() {
        for conn in connections where conn.live == .connected || conn.live == .unstable || conn.live == .connecting {
            disconnect(conn.id)
        }
    }
}

extension AppModel {

    private func buildShellFacts() -> ShellFacts {
        var facts = ShellFacts(wake: wakeFacts, update: updateFacts, crashLogPresent: crashLogPresent)
        facts.updateClock = updateClockFacts
        facts.preferences = preferenceFacts
        facts.crashLogText = crashLogText
        facts.diagnostics = diagnosticsSnapshot
        facts.diagnosticsEvents = diagnosticsEvents
        facts.inspection = inspectionFacts
        facts.connections = connectionsFacts
        facts.forwarding = forwardingFacts
        facts.deadzones = deadzoneFacts
        facts.telemetry = telemetryFacts
        facts.binding = bindingFacts
        facts.setup = setupFacts
        facts.controllerRegistering = controllerRegistering
        facts.inputPaths = inputPathFacts
        facts.directOffers = directOfferFacts
        facts.buttonCheck = buttonCheckFacts
        facts.supportCapture = supportCaptureFacts
        facts.controllerDb = controllerDbFacts
        facts.outcomes = outcomeFacts
        facts.benchRuns = benchRunFacts
        facts.reportPreparation = reportPreparationFacts
        return facts
    }

    private func applyShellFacts(_ next: ShellFacts) {
        assignIfChanged(&wakeFacts, next.wake)
        assignIfChanged(&updateFacts, next.update)
        assignIfChanged(&updateClockFacts, next.updateClock)
        assignIfChanged(&preferenceFacts, next.preferences)
        assignIfChanged(&crashLogPresent, next.crashLogPresent)
        assignIfChanged(&crashLogText, next.crashLogText)
        assignIfChanged(&diagnosticsSnapshot, next.diagnostics)
        assignIfChanged(&diagnosticsEvents, next.diagnosticsEvents)
        assignIfChanged(&inspectionFacts, next.inspection)
        assignIfChanged(&connectionsFacts, next.connections)
        assignIfChanged(&forwardingFacts, next.forwarding)
        assignIfChanged(&deadzoneFacts, next.deadzones)
        assignIfChanged(&telemetryFacts, next.telemetry)
        assignIfChanged(&bindingFacts, next.binding)
        assignIfChanged(&setupFacts, next.setup)
        assignIfChanged(&controllerRegistering, next.controllerRegistering)
        assignIfChanged(&inputPathFacts, next.inputPaths)
        assignIfChanged(&directOfferFacts, next.directOffers)
        assignIfChanged(&buttonCheckFacts, next.buttonCheck)
        assignIfChanged(&supportCaptureFacts, next.supportCapture)
        assignIfChanged(&controllerDbFacts, next.controllerDb)
        assignIfChanged(&outcomeFacts, next.outcomes)
        assignIfChanged(&benchRunFacts, next.benchRuns)
        assignIfChanged(&reportPreparationFacts, next.reportPreparation)
    }

    func observeShellFacts() {
        refreshCrashLogPresence()
        wakeState.statePublisher
            .sink { [weak self] wake in self?.wakeFacts = wake }
            .store(in: &cancellables)
        updates.statePublisher
            .sink { [weak self] update in self?.updateFacts = update }
            .store(in: &cancellables)
        observeConnectionsFacts()
        observeForwarding()
        wifi.anyControllerRegisteringPublisher
            .sink { [weak self] registering in self?.controllerRegistering = registering }
            .store(in: &cancellables)
        observeTelemetry()
        observeBindingFacts()
        observeBindingMemory()
        observeSetup()
        observePreferences()
        observeDiagnosticsFacts()
        observeInputPaths()
        observeControllerDb()
    }

    /// The pages fold the global switches with each controller's own.
    private func observeForwarding() {
        settings.changes
            .prepend(())
            .sink { [weak self] in self?.refreshForwarding() }
            .store(in: &cancellables)
    }

    private func refreshForwarding() {
        forwardingFacts = settings.flags
    }

    private func observeTelemetry() {
        telemetry.use(counts: { [weak self] in self?.inputCounts() ?? InputCounts() }, clockUs: uptimeUs)
        telemetry.statePublisher
            .sink { [weak self] rates in self?.telemetryFacts = rates }
            .store(in: &cancellables)
        hub.hostTelemetry.statePublisher
            .sink { [weak self] live in
                guard let self, hostTelemetry != live else { return }
                hostTelemetry = live
            }
            .store(in: &cancellables)
    }

    private func inputCounts() -> InputCounts {
        let pads = input.processor.tallySnapshot()
        return InputCounts(reports: pads.reports, motion: pads.motion, sends: input.processor.sent.current())
    }

    /// The crash log is read again, for a page that shows whether it waits
    /// or what it says.
    func refreshCrashLogPresence() {
        crashLogPresent = crashLog.exists
        crashLogText = crashLog.read()
    }
}

private func assignIfChanged<T: Equatable>(_ target: inout T, _ value: T) {
    if target != value {
        target = value
    }
}

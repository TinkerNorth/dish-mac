// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Thin `@Observable` UI store for Diagnostics, flight recorder, Support report,
/// Crash report, Controller inspector, Button check, and live input telemetry
/// (`10 <= 12` flat stored properties).
@MainActor
@Observable
package final class DiagnosticsStore {

    package internal(set) var snapshot = DiagnosticsSnapshot()
    package internal(set) var events: [DiagnosticsEvent] = []
    package internal(set) var controllerDbFacts = ControllerDbStatus()
    package internal(set) var supportReportFacts = SupportReportFacts()
    package internal(set) var crashReportFacts = CrashReportFacts()
    package internal(set) var inspectorPageFacts = InspectorPageFacts()
    package internal(set) var buttonCheckFacts: ButtonCheckFacts?
    package internal(set) var supportCaptureFacts: SupportCaptureFacts?
    package internal(set) var telemetryFacts = InputTelemetry()

    @ObservationIgnored weak var container: AppContainer?

    package init() {}

    package var mailFacts: DiagnosticsMailFacts {
        container?.coordinators.diagnostics.diagnosticsMailFacts ?? DiagnosticsMailFacts(version: "", model: "")
    }
}

package extension DiagnosticsStore {

    func writeDiagnosticsBundle() -> URL? {
        container?.coordinators.diagnostics.writeDiagnosticsBundle()
    }

    func supportReportPreview(_ draft: SupportReportDraft) -> String {
        container?.coordinators.diagnostics.supportReportPreview(draft) ?? ""
    }

    func writeSupportReport(_ draft: SupportReportDraft) -> URL? {
        container?.coordinators.diagnostics.writeSupportReport(draft)
    }

    func discardCrashLog() {
        container?.coordinators.diagnostics.discardCrashLog()
    }

    func answerTestOutcome(slotId: String, worked: Bool) {
        container?.coordinators.diagnostics.answerTestOutcome(slotId: slotId, worked: worked)
    }

    func startStickTest(_ kind: StickTestKind) {
        container?.coordinators.diagnostics.startStickTest(kind)
    }

    func runFeedbackTest(_ test: FeedbackTest, slotId: String) {
        container?.coordinators.diagnostics.runFeedbackTest(test, slotId: slotId)
    }

    func playTestTone(slotId: String) {
        container?.coordinators.diagnostics.playTestTone(slotId: slotId)
    }

    func playHapticsTone(slotId: String) {
        container?.coordinators.diagnostics.playHapticsTone(slotId: slotId)
    }

    func startMicMeter(slotId: String) {
        container?.coordinators.diagnostics.startMicMeter(slotId: slotId)
    }

    func stopMicMeter(slotId: String) {
        container?.coordinators.diagnostics.stopMicMeter(slotId: slotId)
    }

    func skipButtonCheckStep() {
        container?.coordinators.diagnostics.skipButtonCheckStep()
    }

    func resetButtonCheck() {
        container?.coordinators.diagnostics.resetButtonCheck()
    }

    func restartButtonCheck() {
        container?.coordinators.diagnostics.restartButtonCheck()
    }

    func nextSupportStep() {
        container?.coordinators.diagnostics.nextSupportStep()
    }

    func skipSupportStep() {
        container?.coordinators.diagnostics.skipSupportStep()
    }
}

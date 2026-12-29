// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning diagnostics bundles, support reports,
/// crash logs, controller DB checks, inspector tests, feedback bench, and button check.
@MainActor
package final class DiagnosticsCoordinator {

    private let runtime: EngineRuntime
    private let diagnosticsStore: DiagnosticsStore
    private let settingsStore: SettingsStore

    init(
        runtime: EngineRuntime,
        diagnosticsStore: DiagnosticsStore,
        settingsStore: SettingsStore
    ) {
        self.runtime = runtime
        self.diagnosticsStore = diagnosticsStore
        self.settingsStore = settingsStore
    }

    package var diagnosticsMailFacts: DiagnosticsMailFacts {
        DiagnosticsMailFacts(version: runtime.appVersion, model: runtime.machine.model)
    }

    package func setControllerUpdatesEnabled(_ enabled: Bool) {
        runtime.prefs.controllerDb.setChecksEnabled(enabled)
    }

    package func checkControllerUpdatesNow() {
        runtime.controllerDb.checkNow()
    }

    package func answerTestOutcome(slotId: String, worked: Bool) {
        runtime.outcomes.answer(slotId: slotId, worked: worked)
    }

    package func discardCrashLog() {
        runtime.crashLog.discard()
        refreshCrashLogPresence()
    }

    package func refreshCrashLogPresence() {
        let present = runtime.crashLog.exists
        let text = runtime.crashLog.read()
        if diagnosticsStore.crashReportFacts.crashLogPresent != present {
            diagnosticsStore.crashReportFacts.crashLogPresent = present
        }
        if diagnosticsStore.crashReportFacts.crashLogText != text {
            diagnosticsStore.crashReportFacts.crashLogText = text
        }
        if settingsStore.pageFacts.crashLogPresent != present {
            settingsStore.pageFacts.crashLogPresent = present
        }
    }

    package func diagnosticsBundleData(atMs: Int64) -> Data {
        diagnosticsBundleJSON(diagnosticsBundleFacts(bundleInputs(atMs: atMs)))
    }

    package func writeDiagnosticsBundle() -> URL? {
        let atMs = currentWallClockMs()
        return writeBundle(diagnosticsBundleData(atMs: atMs), atMs: atMs)
    }

    package func supportReportData(_ draft: SupportReportDraft, atMs: Int64) -> Data {
        runtime.diagnostics.refresh()
        var inputs = bundleInputs(atMs: atMs)
        inputs.report = draft
        inputs.preparation = runtime.reportPreparation.state.data
        return diagnosticsBundleJSON(diagnosticsBundleFacts(inputs))
    }

    package func supportReportPreview(_ draft: SupportReportDraft) -> String {
        String(bytes: supportReportData(draft, atMs: currentWallClockMs()), encoding: .utf8) ?? ""
    }

    package func writeSupportReport(_ draft: SupportReportDraft) -> URL? {
        let atMs = currentWallClockMs()
        return writeBundle(supportReportData(draft, atMs: atMs), atMs: atMs)
    }

    package func inspect(slotId: String) {
        runtime.inspector.arm(slotId)
    }

    package func stopInspecting() {
        runtime.inspector.disarm()
    }

    package func startStickTest(_ kind: StickTestKind) {
        runtime.inspector.startStickTest(kind)
    }

    package func runFeedbackTest(_ test: FeedbackTest, slotId: String) {
        runtime.bench.run(test, slotId: slotId)
    }

    package func playTestTone(slotId: String) {
        playTone(slotId: slotId, on: .speaker, test: .tone)
    }

    package func playHapticsTone(slotId: String) {
        playTone(slotId: slotId, on: .haptics, test: .haptics)
    }

    package func startMicMeter(slotId: String) {
        let listening = runtime.audio.engine.startMicMeter(for: slotId) { [weak self] in
            self?.runtime.outcomes.ended(.microphone, slotId: slotId)
        }
        guard listening else { return }
        runtime.outcomes.started(.microphone, slotId: slotId)
    }

    package func stopMicMeter(slotId: String) {
        runtime.audio.engine.stopMicMeter(for: slotId)
    }

    package func skipButtonCheckStep() {
        runtime.input.paths.buttonCheck.send(.skip)
    }

    package func resetButtonCheck() {
        runtime.input.paths.buttonCheck.send(.reset)
    }

    package func restartButtonCheck() {
        runtime.input.paths.buttonCheck.send(.restart)
    }

    package func nextSupportStep() {
        runtime.input.paths.support.send(.next)
    }

    package func skipSupportStep() {
        runtime.input.paths.support.send(.skip)
    }

    func recordInputPath(_ record: InputPathRecord) {
        runtime.diagnosticsLog.record([pathEvent(record.subject, record.note, atMs: currentWallClockMs())])
    }

    func openSupportReport() {
        runtime.diagnostics.start()
        runtime.reportPreparation.prepare()
    }

    func leaveInspector(slotId: String) {
        stopInspecting()
        stopMicMeter(slotId: slotId)
    }

    private func currentWallClockMs() -> Int64 {
        Int64(runtime.clock.now().timeIntervalSince1970 * 1000)
    }

    private func playTone(slotId: String, on lane: ToneLane, test: InspectorTest) {
        let playing = runtime.audio.engine.playTone(for: slotId, on: lane) { [weak self] in
            self?.runtime.outcomes.ended(test, slotId: slotId)
        }
        guard playing else { return }
        runtime.outcomes.started(test, slotId: slotId)
    }

    private func writeBundle(_ data: Data, atMs: Int64) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dish-diagnostics-\(UUID().uuidString)")
        let file = folder.appendingPathComponent(diagnosticsBundleFileName(app: BundleIdentity.appName, atMs: atMs))
        let made = (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
        guard made else { return nil }
        let written = (try? data.write(to: file, options: .atomic)) != nil
        return written ? file : nil
    }

    private func bundleInputs(atMs: Int64) -> DiagnosticsBundleInputs {
        let snapshot = runtime.diagnostics.state
        var inputs = DiagnosticsBundleInputs(
            createdAtMs: atMs,
            app: BundleAppFacts(
                name: BundleIdentity.appName,
                version: runtime.appVersion,
                build: runtime.appVersion,
                flavor: BundleIdentity.flavor
            ),
            machine: runtime.machine,
            snapshot: snapshot,
            events: runtime.diagnosticsLog.state,
            outcomes: runtime.outcomes.state,
            capture: runtime.input.paths.support.lastFinished,
            hostVersions: runtime.wifi.capabilities.mapValues(\.serverVersion)
        )
        let records = padRecords(snapshot.pads)
        let hostIds = snapshot.hosts.map(\.id)
        let wifi = runtime.wifi
        inputs.sessions = keyed(hostIds) { id in wifi.sessionFacts(id, records: records) }
        inputs.capabilities = keyed(hostIds, wifi.capabilitiesFacts)
        inputs.padReadings = Dictionary(uniqueKeysWithValues: snapshot.pads.map { ($0.slot.id, padPathReading($0)) })
        return inputs
    }

    private func padPathReading(_ pad: PadDiagnostics) -> PadPathReading {
        let slotId = pad.slot.id
        let latest = runtime.input.processor.latestInput(slotId).map { LatestInputFacts(frames: $0.reports, last: $0.filtered) }
        let rate = diagnosticsStore.telemetryFacts.pads[slotId]?.reportHz ?? pad.inputPath?.rawReportHz
        return PadPathReading(latest: latest, rateHz: rate, output: runtime.input.feedback.outputCounts(slotId: slotId))
    }
}

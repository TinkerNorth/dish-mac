// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Pure stateful value evaluator for M-06 / D-102 live Play diagnostics:
/// 5 s sustained congestion hysteresis (`> 5%` trigger, `<= 3%` clear),
/// 4 s zero-packet UDP blocked detection, and headless capture-blocked detection.
package struct ScreenLiveDiagnosticsEvaluator: Equatable, Sendable {
    package static let congestionHoldSeconds: TimeInterval = 5.0
    package static let congestionTriggerLossPercent = 5.0
    package static let congestionClearLossPercent = 3.0
    package static let udpMediaBlockedTimeoutSeconds: TimeInterval = 4.0

    package private(set) var activeDiagnostic: StreamActiveDiagnostic?
    private var congestedSince: Date?
    private var congestionDismissedForStreamId: UInt32?
    private var streamOpenedWithoutPictureAt: Date?
    private var diagnosticDismissed: StreamActiveDiagnostic?

    package init() {}

    package mutating func resetForNewStream(now: Date) {
        congestedSince = nil
        congestionDismissedForStreamId = nil
        diagnosticDismissed = nil
        streamOpenedWithoutPictureAt = now
        activeDiagnostic = nil
    }

    package mutating func setActiveDiagnostic(_ diagnostic: StreamActiveDiagnostic?) {
        activeDiagnostic = diagnostic
    }

    package mutating func dismiss(currentStreamId: UInt32) -> StreamActiveDiagnostic? {
        guard let current = activeDiagnostic else { return nil }
        if current == .congestion {
            congestionDismissedForStreamId = currentStreamId
        }
        diagnosticDismissed = current
        activeDiagnostic = nil
        return current
    }

    package mutating func evaluate(
        telemetry: ScreenMediaTelemetry,
        isSatellitePlayOpen: Bool,
        mediaPort: Int,
        currentStreamId: UInt32,
        now: Date
    ) -> StreamActiveDiagnostic? {
        if case .decoderFallbackFailed = activeDiagnostic {
            return activeDiagnostic
        }
        if telemetry.hasFirstPicture {
            streamOpenedWithoutPictureAt = nil
            if case .udpMediaBlocked = activeDiagnostic {
                activeDiagnostic = nil
            }
        }
        if telemetry.isCaptureBlocked {
            activeDiagnostic = .headlessMonitorOff
            return activeDiagnostic
        }
        if activeDiagnostic == .headlessMonitorOff {
            activeDiagnostic = nil
        }
        if evaluateUdpBlocked(
            telemetry: telemetry,
            isSatellitePlayOpen: isSatellitePlayOpen,
            mediaPort: mediaPort,
            now: now
        ) {
            return activeDiagnostic
        }
        evaluateCongestionHysteresis(lossPercent: telemetry.lossPercent, currentStreamId: currentStreamId, now: now)
        return activeDiagnostic
    }

    private mutating func evaluateUdpBlocked(
        telemetry: ScreenMediaTelemetry,
        isSatellitePlayOpen: Bool,
        mediaPort: Int,
        now: Date
    ) -> Bool {
        guard isSatellitePlayOpen, !telemetry.hasFirstPicture, telemetry.acceptedDatagrams == 0 else { return false }
        if streamOpenedWithoutPictureAt == nil {
            streamOpenedWithoutPictureAt = now
            return false
        }
        guard let openedAt = streamOpenedWithoutPictureAt,
              now.timeIntervalSince(openedAt) >= Self.udpMediaBlockedTimeoutSeconds else
        {
            return false
        }
        let candidate = StreamActiveDiagnostic.udpMediaBlocked(port: mediaPort)
        if diagnosticDismissed != candidate {
            activeDiagnostic = candidate
        }
        return true
    }

    private mutating func evaluateCongestionHysteresis(lossPercent: Double, currentStreamId: UInt32, now: Date) {
        if lossPercent > Self.congestionTriggerLossPercent {
            if congestedSince == nil {
                congestedSince = now
            }
            if let since = congestedSince,
               now.timeIntervalSince(since) >= Self.congestionHoldSeconds,
               congestionDismissedForStreamId != currentStreamId
            {
                activeDiagnostic = .congestion
            }
        } else if lossPercent <= Self.congestionClearLossPercent {
            congestedSince = nil
            if activeDiagnostic == .congestion {
                activeDiagnostic = nil
            }
        }
    }
}

/// Owns all Screen control-plane timers via injected `ClockPort` + `MainActorTicker`:
/// 8 s graceful-close escalation, 600 s local-ending lapse, 3 s transient sound banners,
/// 1 Hz maintenance loop, 2 Hz telemetry ticker, and `ScreenLiveDiagnosticsEvaluator`.
@MainActor
final class ScreenAppCloseAndWatchCoordinator {

    static let closeGraceSeconds: TimeInterval = 8.0
    static let transientBannerSeconds: TimeInterval = 3.0
    static let localEndingLapseSeconds: TimeInterval = 600.0

    let clock: any ClockPort
    var diagnostics = ScreenLiveDiagnosticsEvaluator()

    private let ticker: any MainActorTicker
    private var closingTrackers: [String: ClosingAppTracker] = [:]
    private var localEndingTimers: [String: Date] = [:]
    private var couldntPlaySoundTimers: [String: Date] = [:]
    private var soundOffBannerTimers: [String: Date] = [:]
    private var lastObservedAudioRoute: [String: ScreenAudioRoute?] = [:]
    private var maintenanceHandle: (any TickerHandle)?
    private var telemetryHandle: (any TickerHandle)?
    private var lastObservedPublishedFrames: Int64 = 0

    init(
        clock: any ClockPort = SystemClock(),
        ticker: any MainActorTicker = TimerTicker()
    ) {
        self.clock = clock
        self.ticker = ticker
    }

    func stop() {
        maintenanceHandle?.cancel()
        maintenanceHandle = nil
        telemetryHandle?.cancel()
        telemetryHandle = nil
    }

    func startMaintenanceLoop(onTick: @escaping @MainActor () -> Void) {
        maintenanceHandle?.cancel()
        maintenanceHandle = ticker.scheduleRepeating(every: 1.0, onTick)
    }

    func reconcileTelemetryTicker(shouldRun: Bool, onTick: @escaping @MainActor () -> Void) {
        if shouldRun {
            onTick()
            guard telemetryHandle == nil else { return }
            telemetryHandle = ticker.scheduleRepeating(every: 0.5, onTick)
        } else {
            telemetryHandle?.cancel()
            telemetryHandle = nil
        }
    }

    /// Runs 1 Hz housekeeping: prunes 600 s endings, escalates 8 s closes, clears 3 s banners,
    /// and advances display wake still-picture watchdog. Returns `true` if any UI snapshot changed.
    func maintenanceTick(
        now: Date? = nil,
        snapshots: inout [String: PcScreenSnapshot],
        displayWake: ScreenDisplayWakeController,
        frameMailbox: ScreenFrameMailbox
    ) -> Bool {
        let timestamp = now ?? clock.now()
        pruneExpiredLocalEndings(now: timestamp, snapshots: &snapshots)
        let escalated = escalateTimedOutCloses(now: timestamp, snapshots: &snapshots)
        let cleared = clearTransientBanners(now: timestamp, snapshots: &snapshots)
        let published = frameMailbox.publishedCount
        if published != lastObservedPublishedFrames {
            lastObservedPublishedFrames = published
            displayWake.noteFrameChanged()
        }
        displayWake.evaluate()
        return escalated || cleared
    }

    func beginCloseApp(connectionId id: String, appId: String, appName: String, snapshots: inout [String: PcScreenSnapshot]) {
        closingTrackers[id] = ClosingAppTracker(
            appId: appId,
            appName: appName,
            startedAt: clock.now(),
            sawClosingTrue: false,
            deleteCompleted: false
        )
        if var snap = snapshots[id] {
            snap.closingAppId = appId
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snapshots[id] = snap
        }
    }

    func markCloseDeleteCompleted(connectionId id: String, appId: String) {
        if var tracker = closingTrackers[id], tracker.appId == appId {
            tracker.deleteCompleted = true
            closingTrackers[id] = tracker
        }
    }

    func cancelCloseTracker(connectionId id: String, snapshots: inout [String: PcScreenSnapshot]) {
        closingTrackers.removeValue(forKey: id)
        if var snap = snapshots[id] {
            snap.closingAppId = nil
            snapshots[id] = snap
        }
    }

    func recordLocalEnding(_ ending: LocalPictureEnding, for id: String, snapshots: inout [String: PcScreenSnapshot]) {
        localEndingTimers[id] = clock.now()
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.localEnding = ending
        snapshots[id] = snap
    }

    func clearLocalEnding(for id: String, snapshots: inout [String: PcScreenSnapshot]) {
        localEndingTimers.removeValue(forKey: id)
        snapshots[id]?.localEnding = nil
    }

    func clearLocalEndingTimer(for id: String) {
        localEndingTimers.removeValue(forKey: id)
    }

    func updateCouldntPlaySound(
        for id: String,
        failed: Bool,
        snapshots: inout [String: PcScreenSnapshot]
    ) {
        if failed {
            couldntPlaySoundTimers[id] = clock.now()
            var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
            snap.couldntPlaySound = true
            snapshots[id] = snap
        } else {
            couldntPlaySoundTimers.removeValue(forKey: id)
            if var snap = snapshots[id], snap.couldntPlaySound {
                snap.couldntPlaySound = false
                snapshots[id] = snap
            }
        }
    }

    func armSoundOffBanner(for id: String, now: Date? = nil, snapshots: inout [String: PcScreenSnapshot]) {
        soundOffBannerTimers[id] = now ?? clock.now()
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.soundOffBannerActive = true
        snapshots[id] = snap
    }

    func reconcileSoundOffBanner(state: ScreenStateResponse, for id: String, into snap: inout PcScreenSnapshot) {
        let previous = lastObservedAudioRoute[id].flatMap(\.self)
        let current = state.audio.route
        lastObservedAudioRoute[id] = current
        if current == .off, previous != .off {
            soundOffBannerTimers[id] = clock.now()
            snap.soundOffBannerActive = true
        } else if current != .off {
            soundOffBannerTimers.removeValue(forKey: id)
            snap.soundOffBannerActive = false
        }
    }

    func reconcileClosingTracker(state: ScreenStateResponse, for id: String, into snap: inout PcScreenSnapshot) {
        clearFinishedStillRunning(state: state, into: &snap)
        adoptServerReportedStillRunning(state: state, for: id, into: &snap)
        guard var tracker = closingTrackers[id] else { return }
        let app = state.apps.first { $0.id == tracker.appId }
        if app?.closeState == .stillRunning {
            closingTrackers.removeValue(forKey: id)
            snap.closingAppId = nil
            snap.stillRunningAppId = tracker.appId
            snap.stillRunningAppName = tracker.appName
            return
        }
        if app?.closing == true || app?.closeState == .closing {
            tracker.sawClosingTrue = true
            closingTrackers[id] = tracker
            snap.closingAppId = tracker.appId
            return
        }
        guard tracker.sawClosingTrue || tracker.deleteCompleted else {
            snap.closingAppId = tracker.appId
            return
        }
        finishCloseTracker(tracker: tracker, app: app, for: id, into: &snap)
    }

    private func clearFinishedStillRunning(state: ScreenStateResponse, into snap: inout PcScreenSnapshot) {
        guard let stillId = snap.stillRunningAppId else { return }
        let app = state.apps.first { $0.id == stillId }
        if app == nil || app?.running == false {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
        }
    }

    private func adoptServerReportedStillRunning(state: ScreenStateResponse, for id: String, into snap: inout PcScreenSnapshot) {
        guard closingTrackers[id] == nil,
              let reported = state.apps.first(where: { $0.closeState == .stillRunning && $0.running }) else
        {
            return
        }
        snap.stillRunningAppId = reported.id
        snap.stillRunningAppName = reported.name
    }

    private func finishCloseTracker(
        tracker: ClosingAppTracker,
        app: ScreenApp?,
        for id: String,
        into snap: inout PcScreenSnapshot
    ) {
        closingTrackers.removeValue(forKey: id)
        snap.closingAppId = nil
        if app == nil || app?.running == false {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
        } else {
            snap.stillRunningAppId = tracker.appId
            snap.stillRunningAppName = tracker.appName
        }
    }

    private func pruneExpiredLocalEndings(now: Date, snapshots: inout [String: PcScreenSnapshot]) {
        for (id, recordedAt) in localEndingTimers where now.timeIntervalSince(recordedAt) >= Self.localEndingLapseSeconds {
            localEndingTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.localEnding = nil
                snapshots[id] = snap
            }
        }
    }

    private func escalateTimedOutCloses(now: Date, snapshots: inout [String: PcScreenSnapshot]) -> Bool {
        var changed = false
        for (id, tracker) in closingTrackers where now.timeIntervalSince(tracker.startedAt) >= Self.closeGraceSeconds {
            closingTrackers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.closingAppId = nil
                snap.stillRunningAppId = tracker.appId
                snap.stillRunningAppName = tracker.appName
                snapshots[id] = snap
                changed = true
            }
        }
        return changed
    }

    private func clearTransientBanners(now: Date, snapshots: inout [String: PcScreenSnapshot]) -> Bool {
        var changed = false
        for (id, startedAt) in couldntPlaySoundTimers where now.timeIntervalSince(startedAt) >= Self.transientBannerSeconds {
            couldntPlaySoundTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.couldntPlaySound = false
                snapshots[id] = snap
                changed = true
            }
        }
        for (id, startedAt) in soundOffBannerTimers where now.timeIntervalSince(startedAt) >= Self.transientBannerSeconds {
            soundOffBannerTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.soundOffBannerActive = false
                snapshots[id] = snap
                changed = true
            }
        }
        return changed
    }
}

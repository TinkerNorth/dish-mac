// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Sustained congestion hysteresis, 4 s zero-packet UDP blocked detection,
// headless monitor off detection, and one-click Switch to H.264 fatal decoder
// recovery (M-06 / D-102).

import DishCore
import Foundation

extension ScreenCoordinator {
    static let congestionHoldSeconds: TimeInterval = 5.0
    static let congestionTriggerLossPercent = 5.0
    static let congestionClearLossPercent = 3.0
    static let udpMediaBlockedTimeoutSeconds: TimeInterval = 4.0

    /// Evaluates sustained 5 s congestion hysteresis, 4 s zero-packet UDP blocked,
    /// and headless capture-blocked conditions without churning `playWindow` on benign ticks.
    func evaluateLiveDiagnostics(telemetry: ScreenMediaTelemetry, now: Date = Date()) {
        if case .decoderFallbackFailed = activeDiagnostic {
            return
        }
        if telemetry.hasFirstPicture {
            streamOpenedWithoutPictureAt = nil
            if case .udpMediaBlocked = activeDiagnostic {
                setActiveDiagnostic(nil)
            }
        }
        if telemetry.isCaptureBlocked {
            setActiveDiagnostic(.headlessMonitorOff)
            return
        }
        if activeDiagnostic == .headlessMonitorOff {
            setActiveDiagnostic(nil)
        }
        if evaluateUdpBlocked(telemetry: telemetry, now: now) {
            return
        }
        evaluateCongestionHysteresis(lossPercent: telemetry.lossPercent, now: now)
    }

    private func evaluateUdpBlocked(telemetry: ScreenMediaTelemetry, now: Date) -> Bool {
        guard case let .satellite(satId) = activePlaySession,
              playWindow.isOpen,
              !telemetry.hasFirstPicture,
              telemetry.acceptedDatagrams == 0 else
        {
            return false
        }
        if streamOpenedWithoutPictureAt == nil {
            streamOpenedWithoutPictureAt = now
            return false
        }
        guard let openedAt = streamOpenedWithoutPictureAt,
              now.timeIntervalSince(openedAt) >= Self.udpMediaBlockedTimeoutSeconds else
        {
            return false
        }
        let mediaPort = Int(snapshots[satId]?.state?.stream?.port ?? ProtocolConstants.defaultScreenPort)
        let candidate = StreamActiveDiagnostic.udpMediaBlocked(port: mediaPort)
        if diagnosticDismissed != candidate {
            setActiveDiagnostic(candidate)
        }
        return true
    }

    func evaluateCongestionHysteresis(lossPercent: Double, now: Date) {
        let currentStreamId = activeSession?.streamId ?? 0
        if lossPercent > Self.congestionTriggerLossPercent {
            if congestedSince == nil {
                congestedSince = now
            }
            if let since = congestedSince,
               now.timeIntervalSince(since) >= Self.congestionHoldSeconds,
               congestionDismissedForStreamId != currentStreamId
            {
                setActiveDiagnostic(.congestion)
            }
        } else if lossPercent <= Self.congestionClearLossPercent {
            congestedSince = nil
            if activeDiagnostic == .congestion {
                setActiveDiagnostic(nil)
            }
        }
    }

    func setActiveDiagnostic(_ diagnostic: StreamActiveDiagnostic?) {
        guard activeDiagnostic != diagnostic else { return }
        activeDiagnostic = diagnostic
        if playWindow.activeDiagnostic != diagnostic {
            playWindow.activeDiagnostic = diagnostic
        }
    }

    func resetDiagnosticsForNewStream() {
        congestedSince = nil
        congestionDismissedForStreamId = nil
        diagnosticDismissed = nil
        streamOpenedWithoutPictureAt = Date()
        setActiveDiagnostic(nil)
    }

    /// Dismisses the currently visible single-fix diagnostic banner for this stream.
    package func dismissDiagnosticHint() {
        guard let current = activeDiagnostic else { return }
        if current == .congestion {
            congestionDismissedForStreamId = activeSession?.streamId ?? 0
        }
        diagnosticDismissed = current
        setActiveDiagnostic(nil)
        if case .decoderFallbackFailed = current, case let .satellite(satId) = activePlaySession {
            Task { @MainActor [weak self] in
                await self?.stopPicture(connectionId: satId, alsoStopSoundHere: false)
                self?.closePlayWindowUI()
            }
        }
    }

    /// One-click fatal AV1/HEVC decoder recovery: switches Tier-4 `This session`
    /// codec to H.264 and reconnects the stream while keeping the Play window open.
    package func switchToH264AfterDecoderFailure() async {
        guard let cid = activePlaySession.connectionId else { return }
        var next = liveSessionQuickSettings ?? playWindow.quickSettings
        next.codec = .h264
        resetDiagnosticsForNewStream()
        await applyLiveQuickSettings(connectionId: cid, settings: next)
    }
}

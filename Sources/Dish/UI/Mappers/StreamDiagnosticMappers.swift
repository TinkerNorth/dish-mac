// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Actionable single-fix diagnostic category for D-102 streaming failures.
enum StreamDiagnosticAction: Equatable {
    case checkConnection
    case howToFix
    case lowerBitrate(kbps: Int)
    case switchToH264
}

/// Concrete single-sentence diagnostic + single safe action (D-102, Principle 4).
struct StreamDiagnosticHint: Equatable {
    let message: String
    let actionTitle: String
    let action: StreamDiagnosticAction
}

/// Maps streaming fault conditions to the exact D-102 single-fix diagnostic copy.
enum StreamDiagnosticMappers {

    static func udpMediaBlocked(pcName: String, mediaPort: Int, words: L10n = .app) -> StreamDiagnosticHint {
        StreamDiagnosticHint(
            message: words.udpMediaPortBlocked(pcName, mediaPort),
            actionTitle: words.checkConnectionAction,
            action: .checkConnection
        )
    }

    static func headlessMonitorOff(pcName: String, words: L10n = .app) -> StreamDiagnosticHint {
        StreamDiagnosticHint(
            message: words.headlessMonitorOff(pcName),
            actionTitle: words.howToFixAction,
            action: .howToFix
        )
    }

    static func congestion(lossPercent: Double, words: L10n = .app) -> StreamDiagnosticHint? {
        guard lossPercent > 5.0 else { return nil }
        return StreamDiagnosticHint(
            message: words.congestionDetectedHint,
            actionTitle: words.lowerBitrateAction,
            action: .lowerBitrate(kbps: 15000)
        )
    }

    static func decoderFallbackFailed(codecName: String, pcName: String, words: L10n = .app) -> StreamDiagnosticHint {
        StreamDiagnosticHint(
            message: words.decoderFallbackFailed(codecName, pcName),
            actionTitle: words.switchToH264Action,
            action: .switchToH264
        )
    }
}

/// D-102 <= 2-tap fast-track first-run onboarding state (`Find your PC` -> `Ready to go`).
enum FastTrackOnboardingStep: Equatable {
    case findYourPc(title: String, subtitle: String, discoveredCount: Int)
    case readyToGo(title: String, primaryAction: String, secondaryAction: String?, pcId: String)
}

func fastTrackOnboardingStep(
    pairedConnections: [ConnectionSummary],
    discoveredConnections: [ConnectionSummary],
    slots: [ControllerSlot],
    words: L10n = .app
) -> FastTrackOnboardingStep {
    if let readyPc = pairedConnections.first(where: { $0.live != .found && $0.live != .stale }) {
        let pcName = connectionTitle(readyPc)
        let hasPad = slots.contains(where: \.isConnected)
        if hasPad {
            return .readyToGo(
                title: words.readyToGoTitle,
                primaryAction: words.playPcNow(pcName),
                secondaryAction: words.bind,
                pcId: readyPc.id
            )
        }
        return .readyToGo(
            title: words.readyToGoTitle,
            primaryAction: words.startPlaying,
            secondaryAction: words.addAControllerMenu,
            pcId: readyPc.id
        )
    }
    return .findYourPc(
        title: words.findYourPcTitle,
        subtitle: words.findYourPcSubtitle,
        discoveredCount: discoveredConnections.count
    )
}

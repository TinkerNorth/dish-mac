// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// The 12 canonical features of the F1–F3 capability matrix in exact D-70 order.
enum MatrixFeature: Int, CaseIterable, Identifiable {
    case motion
    case touchpad
    case rumble
    case triggerRumble
    case adaptiveTriggers
    case lightbar
    case playerLeds
    case extendedButtons
    case micMuteLed
    case microphone
    case speaker
    case hapticAudio

    var id: Int {
        rawValue
    }
}

struct FeatureMatrixRow: Equatable, Identifiable {
    let id: MatrixFeature
    let label: String
    let verdict: String
    let color: Color
    let help: String
}

/// Computes the 12-feature F1–F3 capability matrix for a controller slot (or draft candidate).
func featureMatrixRows(
    slot: ControllerSlot,
    global: ForwardingFlags,
    micPermitted: Bool = true,
    words: L10n = .app
) -> [FeatureMatrixRow] {
    let flags = effectiveFlags(global: global, slot: slot.preferences)
    let solved = Dictionary(
        uniqueKeysWithValues: capabilityTable(slot, flags, words: words).map { ($0.feature, $0) }
    )
    return MatrixFeature.allCases.map { feature in
        matrixRow(feature, slot: slot, global: global, solved: solved, micPermitted: micPermitted, words: words)
    }
}

private func matrixRow(
    _ feature: MatrixFeature,
    slot: ControllerSlot,
    global: ForwardingFlags,
    solved: [CapFeature: CapabilityRowModel],
    micPermitted: Bool,
    words: L10n
) -> FeatureMatrixRow {
    switch feature {
    case .motion:
        return solvedRow(.motion, label: words.motion, result: solved[.motion], words: words)
    case .touchpad:
        return solvedRow(.touchpad, label: words.pad, result: solved[.touchpad], words: words)
    case .rumble:
        return solvedRow(.rumble, label: words.rumble, result: solved[.rumble], words: words)
    case .triggerRumble:
        let available = slot.capabilities.hasTriggerRumble && global.rumble && slot.preferences.rumble
        let hasHw = slot.capabilities.hasTriggerRumble
        return customRow(.triggerRumble, label: words.triggerRumble, hasHardware: hasHw, active: available, words: words)
    case .adaptiveTriggers:
        return solvedRow(.adaptiveTriggers, label: words.adaptiveTriggers, result: solved[.triggerEffects], words: words)
    case .lightbar:
        return solvedRow(.lightbar, label: words.lightBar, result: solved[.lightbar], words: words)
    case .playerLeds:
        return solvedRow(.playerLeds, label: words.playerLeds, result: solved[.playerLeds], words: words)
    case .extendedButtons:
        return solvedRow(.extendedButtons, label: words.extendedButtons, result: solved[.extendedButtons], words: words)
    case .micMuteLed:
        let hasHw = slot.family == .dualSense && slot.capabilities.hasMic
        let active = hasHw && (slot.hostProbe?.mic ?? false) && slot.preferences.mic
        return customRow(.micMuteLed, label: words.micMuteLed, hasHardware: hasHw, active: active, words: words)
    case .microphone:
        if !micPermitted, slot.preferences.mic, slot.capabilities.hasMic {
            return FeatureMatrixRow(
                id: .microphone,
                label: words.microphone,
                verdict: words.microphoneNeedsAccess,
                color: DishTheme.warning,
                help: words.microphoneNeedsAccess
            )
        }
        return solvedRow(.microphone, label: words.microphone, result: solved[.mic], words: words)
    case .speaker:
        return solvedRow(.speaker, label: words.speaker, result: solved[.speaker], words: words)
    case .hapticAudio:
        let hasHw = slot.capabilities.hasHapticLanes
        let hostHaptics = slot.boundStatus?.hapticAudioAvailable ?? false
        let active = hasHw && hostHaptics && slot.preferences.speaker
        return customRow(.hapticAudio, label: words.hapticAudio, hasHardware: hasHw, active: active, words: words)
    }
}

private func solvedRow(
    _ id: MatrixFeature,
    label: String,
    result: CapabilityRowModel?,
    words: L10n
) -> FeatureMatrixRow {
    guard let result else {
        return FeatureMatrixRow(id: id, label: label, verdict: words.notAvailable, color: DishTheme.muted, help: words.notAvailable)
    }
    let color: Color = switch result.verdict {
    case .available: DishTheme.success
    case .pending: DishTheme.primary
    case .off: DishTheme.warning
    case .unavailable: DishTheme.muted
    }
    return FeatureMatrixRow(id: id, label: label, verdict: result.verdictText, color: color, help: result.help)
}

private func customRow(
    _ id: MatrixFeature,
    label: String,
    hasHardware: Bool,
    active: Bool,
    words: L10n
) -> FeatureMatrixRow {
    if !hasHardware {
        return FeatureMatrixRow(id: id, label: label, verdict: words.notAvailable, color: DishTheme.muted, help: words.notAvailable)
    }
    if active {
        return FeatureMatrixRow(id: id, label: label, verdict: words.allowed, color: DishTheme.success, help: words.allowed)
    }
    return FeatureMatrixRow(id: id, label: label, verdict: words.off, color: DishTheme.warning, help: words.off)
}

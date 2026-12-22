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

/// Inline quick-fix surfaced inside `EditBindingPage`'s `What reaches your game` card (D-88)
/// so users fix Direct input or Microphone access without bouncing tabs.
enum FeatureQuickFix: Equatable {
    case switchToDirect
    case allowMicrophone
}

struct FeatureMatrixRow: Equatable, Identifiable {
    let id: MatrixFeature
    let label: String
    let verdict: String
    let isActive: Bool
    let color: Color
    let help: String
    let quickFix: FeatureQuickFix?
    let quickFixLabel: String?

    init(
        id: MatrixFeature,
        label: String,
        verdict: String,
        color: Color,
        help: String,
        isActive: Bool = false,
        quickFix: FeatureQuickFix? = nil,
        quickFixLabel: String? = nil
    ) {
        self.id = id
        self.label = label
        self.verdict = verdict
        self.isActive = isActive
        self.color = color
        self.help = help
        self.quickFix = quickFix
        self.quickFixLabel = quickFixLabel
    }
}

/// Computes the 12-feature F1–F3 capability matrix for a controller slot (or draft candidate).
func featureMatrixRows(
    slot: ControllerSlot,
    global: ForwardingFlags,
    micPermitted: Bool = true,
    offersDirect: Bool = false,
    words: L10n = .app
) -> [FeatureMatrixRow] {
    let flags = effectiveFlags(global: global, slot: slot.preferences)
    let solved = Dictionary(
        uniqueKeysWithValues: capabilityTable(slot, flags, words: words).map { ($0.feature, $0) }
    )
    let context = MatrixRowContext(
        slot: slot,
        global: global,
        solved: solved,
        micPermitted: micPermitted,
        offersDirect: offersDirect,
        words: words
    )
    return MatrixFeature.allCases.map { matrixRow($0, context: context) }
}

private struct MatrixRowContext {
    let slot: ControllerSlot
    let global: ForwardingFlags
    let solved: [CapFeature: CapabilityRowModel]
    let micPermitted: Bool
    let offersDirect: Bool
    let words: L10n
}

private func matrixRow(_ feature: MatrixFeature, context: MatrixRowContext) -> FeatureMatrixRow {
    let words = context.words
    let solved = context.solved
    switch feature {
    case .motion:
        return solvedRow(.motion, label: words.motion, result: solved[.motion], words: words)
    case .touchpad:
        return solvedRow(.touchpad, label: words.pad, result: solved[.touchpad], words: words)
    case .rumble:
        return solvedRow(.rumble, label: words.rumble, result: solved[.rumble], words: words)
    case .lightbar:
        return solvedRow(.lightbar, label: words.lightBar, result: solved[.lightbar], words: words)
    case .speaker:
        return solvedRow(.speaker, label: words.speaker, result: solved[.speaker], words: words)
    case .adaptiveTriggers:
        return directRow(.adaptiveTriggers, label: words.adaptiveTriggers, cap: .triggerEffects, context: context)
    case .playerLeds:
        return directRow(.playerLeds, label: words.playerLeds, cap: .playerLeds, context: context)
    case .extendedButtons:
        return directRow(.extendedButtons, label: words.extendedButtons, cap: .extendedButtons, context: context)
    case .triggerRumble, .micMuteLed, .microphone, .hapticAudio:
        return specialMatrixRow(feature, context: context)
    }
}

private func directRow(
    _ id: MatrixFeature,
    label: String,
    cap: CapFeature,
    context: MatrixRowContext
) -> FeatureMatrixRow {
    let result = context.solved[cap]
    let directFix = context.offersDirect && result?.verdict != .available
    return solvedRow(id, label: label, result: result, directFix: directFix, words: context.words)
}

private func specialMatrixRow(_ feature: MatrixFeature, context: MatrixRowContext) -> FeatureMatrixRow {
    let words = context.words
    let slot = context.slot
    switch feature {
    case .triggerRumble:
        let hasHw = slot.capabilities.hasTriggerRumble
        let active = hasHw && context.global.rumble && slot.preferences.rumble
        return customRow(.triggerRumble, label: words.triggerRumble, hasHardware: hasHw, active: active, words: words)
    case .micMuteLed:
        let hasHw = slot.family == .dualSense && slot.capabilities.hasMic
        let active = hasHw && (slot.hostProbe?.mic ?? false) && slot.preferences.mic
        return customRow(.micMuteLed, label: words.micMuteLed, hasHardware: hasHw, active: active, words: words)
    case .microphone:
        if !context.micPermitted, slot.preferences.mic, slot.capabilities.hasMic {
            return FeatureMatrixRow(
                id: .microphone,
                label: words.microphone,
                verdict: words.microphoneNeedsAccess,
                color: DishTheme.warning,
                help: words.microphoneNeedsAccess,
                quickFix: .allowMicrophone,
                quickFixLabel: words.allowMenu
            )
        }
        return solvedRow(.microphone, label: words.microphone, result: context.solved[.mic], words: words)
    default:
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
    directFix: Bool = false,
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
    return FeatureMatrixRow(
        id: id,
        label: label,
        verdict: result.verdictText,
        color: color,
        help: result.help,
        isActive: result.verdict == .available,
        quickFix: directFix ? .switchToDirect : nil,
        quickFixLabel: directFix ? words.switchToDirect : nil
    )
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
        return FeatureMatrixRow(id: id, label: label, verdict: words.allowed, color: DishTheme.success, help: words.allowed, isActive: true)
    }
    return FeatureMatrixRow(id: id, label: label, verdict: words.off, color: DishTheme.warning, help: words.off)
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import SwiftUI

/// The overlay's steps and outcome for a binding apply run: nil while none
/// runs or waits to be dismissed.
func applyOverlay(_ progress: ApplyProgress, pad: String, host: String, words: L10n = .app) -> ApplyOverlayState? {
    switch progress {
    case .idle: nil
    case .running(.binding): overlay(steps: (.active, .pending), result: nil, cancel: words.cancel, close: nil, words: words)
    case .running(.applyingOnHost): overlay(steps: (.done, .active), result: nil, cancel: words.cancel, close: nil, words: words)
    case .done: overlay(
            steps: (.done, .done),
            result: landedLine(pad: pad, host: host, words: words),
            cancel: nil,
            close: words.done,
            words: words
        )
    case let .failed(failure): failedOverlay(failure, pad: pad, host: host, words: words)
    }
}

private func landedLine(pad: String, host: String, words: L10n) -> ApplyResultLine {
    ApplyResultLine(text: words.controllerBound(pad, host), color: DishTheme.success)
}

private func failedOverlay(_ failure: ApplyFailure, pad: String, host: String, words: L10n) -> ApplyOverlayState {
    let line = ApplyResultLine(text: failureLine(failure, pad: pad, host: host, words: words), color: DishTheme.error)
    return overlay(steps: failedSteps(failure), result: line, cancel: nil, close: words.close, words: words)
}

private func overlay(
    steps: (ApplyStepPhase, ApplyStepPhase),
    result: ApplyResultLine?,
    cancel: String?,
    close: String?,
    words: L10n
) -> ApplyOverlayState {
    ApplyOverlayState(
        eyebrow: words.applyingEyebrow,
        heading: words.applyingBinding,
        message: words.sendingEachSetting,
        steps: [
            ApplyStepRow(id: 0, title: words.binding, phase: steps.0),
            ApplyStepRow(id: 1, title: words.applyingOnTheHost, phase: steps.1)
        ],
        result: result,
        cancel: cancel,
        close: close
    )
}

private func failedSteps(_ failure: ApplyFailure) -> (ApplyStepPhase, ApplyStepPhase) {
    switch failure {
    case .cancelled, .padGone: (.failed, .pending)
    case .hostUnreachable, .rejected: (.done, .failed)
    }
}

func failureLine(_ failure: ApplyFailure, pad: String, host: String, words: L10n = .app) -> String {
    switch failure {
    case .hostUnreachable: words.couldNotReach(host)
    case .rejected: words.refusedTheBinding(host)
    case .padGone: words.noLongerAvailable(pad)
    case .cancelled: words.applyCancelled
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

func typeStep(
    _ walk: SetupWizardState,
    draft: BindingDraft,
    candidate: ControllerSlot,
    _ inputs: SetupInputs,
    words: L10n = .app
) -> SetupTypeStep {
    let emulate = emulateSection(candidate, draft: draft, words: words)
    let heading = switch walk.hostKind {
    case .moonlight: SetupHeading(title: words.howShouldTheHostSeeIt, subtitle: words.dishAsksTheHostToPlugIn(setupHostName(walk, inputs)))
    case .satellite, nil: SetupHeading(title: words.howShouldThePcSeeIt, subtitle: words.pickTheControllerThePcShouldReport)
    }
    return SetupTypeStep(heading: heading, emulate: emulate, waiting: emulate == nil ? words.waitingOnTheType : nil)
}

func sessionStep(_ draft: BindingDraft, _ inputs: SetupInputs, words: L10n = .app) -> SetupSessionStep {
    let hostId = draft.current.connectionId ?? ""
    let summary = inputs.connections.first { $0.id == hostId }
    let host = summary.map(connectionTitle) ?? hostId
    return SetupSessionStep(
        heading: SetupHeading(title: words.session, subtitle: words.withoutAPick(host)),
        hostId: hostId,
        picker: appPicker(hostId, host: host, facts: inputs.facts.connections.moonlight, words: words)
    )
}

func feelStep(_ candidate: ControllerSlot, words: L10n = .app) -> SetupFeelStep {
    SetupFeelStep(
        heading: SetupHeading(title: words.howShouldItFeel, subtitle: words.onlyTheExtrasBothSupport),
        functions: functionsSection(candidate, words: words),
        footnote: words.nothingHereIsSavedYet
    )
}

/// The binding as it will be drawn: the pad, where it goes and as what,
/// and what carries there; Bind is the first write.
func reviewStep(_ walk: SetupWizardState, candidate: ControllerSlot, _ inputs: SetupInputs, words: L10n = .app) -> SetupReviewStep {
    let host = setupHostName(walk, inputs)
    let flags = effectiveFlags(global: inputs.facts.forwarding, slot: candidate.preferences)
    return SetupReviewStep(
        heading: SetupHeading(title: words.reviewAndBind, subtitle: words.everythingAboveIsDecided),
        lines: [
            SetupReviewLine(label: words.inputSection, value: setupPadName(walk, inputs)),
            SetupReviewLine(label: words.destinationSection, value: host),
            SetupReviewLine(label: words.type, value: emulatedTypeName(candidate.emulation, words: words))
        ],
        carries: carriesSection(capabilityTable(candidate, flags, words: words), words: words),
        footnote: words.nothingOnTheHostHasChangedYet(host)
    )
}

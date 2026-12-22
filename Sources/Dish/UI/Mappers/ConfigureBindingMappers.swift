// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// What Configure binding reads: the pad it was opened for, the rows it can
/// bind to, and the shell's facts (the draft, the candidate, the apply).
struct BindingInputs {
    let slotId: String
    let slots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: ShellFacts
}

/// Configure binding: Input · Destination · Functions · Emulate as · What
/// carries, and the Unbind / Cancel / Apply bar. Every answer lands in the
/// draft; Apply is the one write.
struct ConfigureBindingPageState: Equatable {
    let content: BindingContent
    let overlay: ApplyOverlayState?
    let leave: LeaveDialogState
    let dirty: Bool
    /// Closing the overlay of a run that landed goes back to where the page was opened from.
    let popsOnClose: Bool
}

enum BindingContent: Equatable {
    /// The draft is being opened.
    case opening
    /// The pad left.
    case missing(title: String, body: String)
    case editing(BindingEditorState)
}

struct BindingEditorState: Equatable {
    let draft: BindingDraft
    let input: InputSectionState
    let destination: DestinationSectionState
    let functions: FunctionsSectionState
    /// Nil until a destination is picked: its kind decides the types.
    let emulate: EmulateSectionState?
    let carries: CarriesSectionState
    let bar: BindingBarState
}

struct InputSectionState: Equatable {
    let title: String
    let name: String
    let detail: String
}

struct DestinationSectionState: Equatable {
    let title: String
    let satellites: [DestinationRowState]
    let moonlightTitle: String
    let moonlight: [DestinationRowState]
    /// Nil while there is somewhere to bind to.
    let empty: EmptyHostsState?
    let manage: String
    let customConnection: String
}

struct EmptyHostsState: Equatable {
    let title: String
    let message: String
}

struct DestinationRowState: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let kindLabel: String
    let showsLatency: Bool
    let slotsText: String?
    let chip: ChipState
    let dot: Color
    let selected: Bool
    let borderColor: Color
    let fillColor: Color
    let checkmarkGlyph: String
    let checkmarkColor: Color
    let moonlightStatus: String?
    let moonlightApp: AppPickerState?
}

/// A pickable row's radio glyph, its ink and the row's fill, by whether it is picked.
struct SelectionLook: Equatable {
    let glyph: String
    let ink: Color
    let fill: Color
}

func selectionLook(selected: Bool) -> SelectionLook {
    selected
        ? SelectionLook(glyph: "largecircle.fill.circle", ink: DishTheme.primary, fill: DishTheme.chipFill)
        : SelectionLook(glyph: "circle", ink: DishTheme.muted, fill: DishTheme.surfaceDim)
}

struct FunctionsSectionState: Equatable {
    let title: String
    let switches: [FunctionSwitchState]
    let touchpad: TouchpadPickState?
    let lightbar: LightbarPickState?
    /// Said when the pad has nothing to tune.
    let nothing: String?

    init(
        title: String,
        switches: [FunctionSwitchState],
        touchpad: TouchpadPickState? = nil,
        lightbar: LightbarPickState? = nil,
        nothing: String? = nil
    ) {
        self.title = title
        self.switches = switches
        self.touchpad = touchpad
        self.lightbar = lightbar
        self.nothing = nothing
    }
}

struct LightbarPickState: Equatable {
    let title: String
    let detail: String
    let selected: LightbarMode
    let offInSettingsLabel: String?
    let goToSettingsLabel: String?
}

struct FunctionSwitchState: Equatable, Identifiable {
    let key: SlotSwitch
    let title: String
    let detail: String
    let on: Bool
    let offInSettingsLabel: String?
    let goToSettingsLabel: String?

    init(
        _ key: SlotSwitch,
        _ title: String,
        _ detail: String,
        on: Bool,
        offInSettingsLabel: String? = nil,
        goToSettingsLabel: String? = nil
    ) {
        self.key = key
        self.title = title
        self.detail = detail
        self.on = on
        self.offInSettingsLabel = offInSettingsLabel
        self.goToSettingsLabel = goToSettingsLabel
    }

    var id: String {
        title
    }
}

struct TouchpadPickState: Equatable {
    let title: String
    let options: [TouchpadPickOption]
    let selected: TouchpadPick
    let offInSettingsLabel: String?
    let goToSettingsLabel: String?

    init(
        title: String,
        options: [TouchpadPickOption],
        selected: TouchpadPick,
        offInSettingsLabel: String? = nil,
        goToSettingsLabel: String? = nil
    ) {
        self.title = title
        self.options = options
        self.selected = selected
        self.offInSettingsLabel = offInSettingsLabel
        self.goToSettingsLabel = goToSettingsLabel
    }
}

struct EmulateSectionState: Equatable {
    let title: String
    let options: [EmulateOption]
    let selected: Int?
    let detail: String
}

struct CarriesSectionState: Equatable {
    let title: String
    let summary: String
    let rows: [CarriesRowState]
}

struct CarriesRowState: Equatable, Identifiable {
    let id: CapFeature
    let label: String
    let verdict: String
    let color: Color
    let help: String
}

struct BindingBarState: Equatable {
    /// Present while the page opened on a binding.
    let unbind: String?
    let hint: String
    let cancel: String?
    let apply: String
    let applyEnabled: Bool
}

struct LeaveDialogState: Equatable {
    let title: String
    let message: String
    let discard: String
    let keep: String
}

func configureBindingPageState(_ inputs: BindingInputs, words: L10n = .app) -> ConfigureBindingPageState {
    let binding = inputs.facts.binding
    let slot = inputs.slots.first { $0.id == inputs.slotId }
    let draft = binding.draft.flatMap { $0.slotId == inputs.slotId ? $0 : nil }
    return ConfigureBindingPageState(
        content: bindingContent(slot: slot, draft: draft, inputs, words: words),
        overlay: slot.flatMap { applyOverlay(binding.progress, pad: $0.name, host: destinationName(draft, inputs), words: words) },
        leave: LeaveDialogState(
            title: words.leaveWithoutApplying,
            message: words.changesWillBeDiscarded,
            discard: words.discard,
            keep: words.keepEditing
        ),
        dirty: draft.map(isDirty) ?? false,
        popsOnClose: binding.progress == .done
    )
}

private func bindingContent(slot: ControllerSlot?, draft: BindingDraft?, _ inputs: BindingInputs, words: L10n) -> BindingContent {
    guard let slot else { return .missing(title: words.noControllersConnected, body: words.plugOneIn) }
    guard let draft, let candidate = inputs.facts.binding.candidate else { return .opening }
    return .editing(bindingEditor(slot: slot, draft: draft, candidate: candidate, inputs, words: words))
}

private func bindingEditor(
    slot: ControllerSlot,
    draft: BindingDraft,
    candidate: ControllerSlot,
    _ inputs: BindingInputs,
    words: L10n
) -> BindingEditorState {
    let flags = effectiveFlags(global: inputs.facts.forwarding, slot: candidate.preferences)
    return BindingEditorState(
        draft: draft,
        input: InputSectionState(title: words.inputSection, name: slot.name, detail: padNodeDetail(slot, words: words)),
        destination: destinationSection(slot, draft: draft, connections: inputs.connections, words: words),
        functions: functionsSection(candidate, words: words),
        emulate: emulateSection(candidate, draft: draft, words: words),
        carries: carriesSection(capabilityTable(candidate, flags, words: words), words: words),
        bar: bindingBar(draft, progress: inputs.facts.binding.progress, words: words)
    )
}

// MARK: - Destination

func destinationSection(
    _ slot: ControllerSlot,
    draft: BindingDraft,
    connections: [ConnectionSummary],
    moonlight: MoonlightFacts? = nil,
    words: L10n = .app
) -> DestinationSectionState {
    let offered = bindableConnections(for: slot, in: connections)
    let rows = offered.map {
        destinationRow($0, selected: draft.current.connectionId == $0.id, moonlight: moonlight, words: words)
    }
    let satellites = zip(offered, rows).filter { $0.0.kind != .moonlight }.map(\.1)
    let hosts = zip(offered, rows).filter { $0.0.kind == .moonlight }.map(\.1)
    let empty = offered.isEmpty ? EmptyHostsState(title: words.noHostsFound, message: words.pairAHostThenBind(slot.name)) : nil
    return DestinationSectionState(
        title: words.destinationSection,
        satellites: satellites,
        moonlightTitle: words.moonlightHosts,
        moonlight: hosts,
        empty: empty,
        manage: words.manageConnections,
        customConnection: words.customConnection
    )
}

private func destinationRow(
    _ summary: ConnectionSummary,
    selected: Bool,
    moonlight: MoonlightFacts?,
    words: L10n
) -> DestinationRowState {
    let title = connectionTitle(summary)
    let subtitle = switch summary.kind {
    case .satellite, .bluetooth: connectionAddressLine(summary)
    case .moonlight: words.moonlightHostAt(summary.address)
    }
    let phase = moonlight?.phases[summary.id]
    let selectedMoonlight = selected && summary.kind == .moonlight
    let pickedApp = selectedMoonlight ? moonlight.flatMap { appPicker(summary.id, host: title, facts: $0, words: words) } : nil
    return DestinationRowState(
        id: summary.id,
        title: title,
        subtitle: subtitle,
        kindLabel: summary.kind == .moonlight ? words.moonlightKind : words.satellite,
        showsLatency: showsLatency(summary.live),
        slotsText: words.nOfN(summary.boundSlotIds.count, summary.maxControllers),
        chip: ChipState(text: linkStateText(summary.live, words: words), color: linkDotColor(summary.live)),
        dot: linkDotColor(summary.live),
        selected: selected,
        borderColor: selected ? DishTheme.primary : DishTheme.outlineStrong,
        fillColor: selected ? DishTheme.chipFill : DishTheme.surface,
        checkmarkGlyph: selected ? "checkmark.circle.fill" : "circle",
        checkmarkColor: selected ? DishTheme.primary : DishTheme.muted,
        moonlightStatus: selectedMoonlight ? moonlightStatusLine(summary, phase: phase, words: words) : nil,
        moonlightApp: pickedApp
    )
}

/// Live latency label for a `DestinationRow` leaf, reading decoupled `HostLiveTelemetry`.
func destinationLiveLatency(
    connectionId: String,
    showsLatency: Bool,
    telemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> String? {
    guard showsLatency, let ms = telemetry[connectionId]?.latencyMs else { return nil }
    return words.latencyMs(Int(ms.rounded()))
}

// MARK: - Functions and the type

/// A switch for each feature the pad has; the touchpad's pick offers the
/// mouse only where the destination grants it.
func functionsSection(_ candidate: ControllerSlot, global: ForwardingFlags? = nil, words: L10n = .app) -> FunctionsSectionState {
    let switches = buildFunctionSwitches(candidate, global: global, words: words)
    let touchEnabled = global?.touchpad ?? true
    let touchpad = candidate.capabilities.hasTouchpad
        ? TouchpadPickState(
            title: touchpadPickTitle(candidate, words: words),
            options: touchpadPickOptions(candidate, words: words),
            selected: candidate.preferences.touchpad,
            offInSettingsLabel: touchEnabled ? nil : words.offInSettings,
            goToSettingsLabel: touchEnabled ? nil : words.goToSettings
        )
        : nil
    let lightbarEnabled = global?.lightbar ?? true
    let lightbar = candidate.capabilities.hasLightbar
        ? LightbarPickState(
            title: words.lightBar,
            detail: words.lightbarDetail,
            selected: candidate.preferences.lightbar ? .followGame : .off,
            offInSettingsLabel: lightbarEnabled ? nil : words.offInSettings,
            goToSettingsLabel: lightbarEnabled ? nil : words.goToSettings
        )
        : nil
    let nothing = switches.isEmpty && touchpad == nil && lightbar == nil ? words.nothingToTune : nil
    return FunctionsSectionState(
        title: words.functionsSection,
        switches: switches,
        touchpad: touchpad,
        lightbar: lightbar,
        nothing: nothing
    )
}

private func buildFunctionSwitches(
    _ candidate: ControllerSlot,
    global: ForwardingFlags?,
    words: L10n
) -> [FunctionSwitchState] {
    let caps = candidate.capabilities
    let choice = candidate.preferences
    var switches: [FunctionSwitchState] = []
    if caps.hasMotion {
        switches.append(functionSwitch(
            .motion, words.motion, words.motionSwitchDetail, on: choice.motion, globalOn: global?.motion, words: words
        ))
    }
    if caps.hasRumble {
        switches.append(functionSwitch(
            .rumble, words.rumble, words.rumbleSwitchDetail, on: choice.rumble, globalOn: global?.rumble, words: words
        ))
    }
    if caps.hasMic {
        switches.append(functionSwitch(
            .mic, words.microphone, words.micCarriesYourVoice, on: choice.mic, globalOn: global?.mic, words: words
        ))
    }
    if caps.hasSpeaker {
        switches.append(functionSwitch(
            .speaker, words.controllerSound, words.hostAudioPlaysOnThePad, on: choice.speaker, globalOn: global?.speaker, words: words
        ))
    }
    return switches
}

private func functionSwitch(
    _ key: SlotSwitch,
    _ title: String,
    _ detail: String,
    on: Bool,
    globalOn: Bool?,
    words: L10n
) -> FunctionSwitchState {
    let allowed = globalOn ?? true
    return FunctionSwitchState(
        key,
        title,
        detail,
        on: on,
        offInSettingsLabel: allowed ? nil : words.offInSettings,
        goToSettingsLabel: allowed ? nil : words.goToSettings
    )
}

/// The draft event a function switch sends (`nil` for immediate-only switches like `.lightbar`).
func switchEvent(_ key: SlotSwitch, on: Bool) -> BindingDraftEvent? {
    switch key {
    case .motion: .setMotion(on)
    case .rumble: .setRumble(on)
    case .touchpad: .setTouchpad(on ? .pad : .off)
    case .lightbar: nil
    case .mic: .setMic(on)
    case .speaker: .setSpeaker(on)
    }
}

func emulateSection(_ candidate: ControllerSlot, draft: BindingDraft, words: L10n = .app) -> EmulateSectionState? {
    guard draft.current.connectionId != nil, let emulation = candidate.emulation else { return nil }
    let picker = emulatePicker(for: candidate, emulation, words: words)
    return EmulateSectionState(title: words.emulateAs, options: picker.options, selected: draft.current.emulatedType, detail: picker.detail)
}

// MARK: - What carries

func carriesSection(_ table: [CapabilityRowModel], words: L10n = .app) -> CarriesSectionState {
    let pending = table.allSatisfy { $0.verdict == .pending }
    let carried = table.filter { $0.verdict == .available }.count
    return CarriesSectionState(
        title: words.whatCarries,
        summary: pending ? words.pendingLower : words.carriedOf(carried, table.count),
        rows: table.map { row in
            CarriesRowState(
                id: row.feature,
                label: row.label,
                verdict: row.verdictText,
                color: capabilityVerdictColor(row.verdict),
                help: row.help
            )
        }
    )
}

// MARK: - The bar

func bindingBar(_ draft: BindingDraft, progress: ApplyProgress, words: L10n = .app) -> BindingBarState {
    let openedBound = draft.original.connectionId != nil
    let hint = draft.current.connectionId == nil ? words.pickADestination : words.nothingIsSentUntilYouApply
    return BindingBarState(
        unbind: openedBound ? words.unbind : nil,
        hint: hint,
        cancel: words.cancel,
        apply: openedBound ? words.apply : words.bind,
        applyEnabled: canApply(draft) && !applyInFlight(progress)
    )
}

private func destinationName(_ draft: BindingDraft?, _ inputs: BindingInputs) -> String {
    let id = draft?.current.connectionId
    let summary = inputs.connections.first { $0.id == id }
    return summary.map(connectionTitle) ?? id ?? ""
}

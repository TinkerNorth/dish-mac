// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Pure visual configuration for the 6-control Stream Quick Settings UI (D-101)
/// shared by `PcDetailPage` and the Play Command Overlay `Quality` popover.
struct StreamQuickSettingsVisual: Equatable {
    let sectionTitle: String
    let resolutionLabel: String
    let refreshLabel: String
    let bitrateLabel: String
    let hdrLabel: String
    let pacingLabel: String
    let codecLabel: String
    let audioLabel: String
    let autoLabel: String
    let offLabel: String
    let pacingLowestLabel: String
    let pacingBalancedLabel: String
    let pacingSmoothLabel: String
    let audioStereoLabel: String
    let audio51Label: String
    let audio71Label: String
    let resetLabel: String
    let canReset: Bool
    let settings: StreamQuickSettings
}

func streamQuickSettingsVisual(_ quickSettings: StreamQuickSettings, words: L10n = .app) -> StreamQuickSettingsVisual {
    StreamQuickSettingsVisual(
        sectionTitle: words.streamQualitySection,
        resolutionLabel: words.resolutionLabel,
        refreshLabel: words.refreshRateLabel,
        bitrateLabel: words.bitrateLabel,
        hdrLabel: words.hdrLabel,
        pacingLabel: words.framePacingLabel,
        codecLabel: words.codecLabel,
        audioLabel: words.audioFormatLabel,
        autoLabel: words.auto,
        offLabel: words.off,
        pacingLowestLabel: words.pacingLowestLatency,
        pacingBalancedLabel: words.pacingBalanced,
        pacingSmoothLabel: words.pacingSmooth,
        audioStereoLabel: words.audioStereo,
        audio51Label: words.audioSurround51,
        audio71Label: words.audioSurround71,
        resetLabel: words.resetToAuto,
        canReset: !quickSettings.isAllAuto,
        settings: quickSettings
    )
}

/// Progressive-disclosure 6-control Stream Quick Settings form (Auto by default, D-101).
struct StreamQuickSettingsForm: View {
    let visual: StreamQuickSettingsVisual
    let onChange: (StreamQuickSettings) -> Void
    let onReset: () -> Void

    private static let bitratePresets: [Int] = [0, 15000, 30000, 50000, 80000, 120_000, 200_000]

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            resolutionPicker
            refreshPicker
            bitratePicker
            hdrPicker
            pacingPicker
            codecPicker
            audioPicker
            if visual.canReset {
                HStack {
                    Spacer(minLength: 0)
                    Button(visual.resetLabel, action: onReset)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
            }
        }
    }

    private var resolutionPicker: some View {
        Picker(visual.resolutionLabel, selection: binding(\.resolution)) {
            Text(visual.autoLabel).tag(StreamResolutionPreset.auto)
            ForEach(StreamResolutionPreset.allCases.filter { $0 != .auto }, id: \.self) { preset in
                Text(resolutionDisplayLabel(preset)).tag(preset)
            }
        }
        .pickerStyle(.menu)
    }

    private var refreshPicker: some View {
        Picker(visual.refreshLabel, selection: binding(\.refresh)) {
            Text(visual.autoLabel).tag(StreamRefreshPreset.auto)
            ForEach(StreamRefreshPreset.allCases.filter { $0 != .auto }, id: \.self) { preset in
                Text(refreshDisplayLabel(preset)).tag(preset)
            }
        }
        .pickerStyle(.menu)
    }

    private var bitratePicker: some View {
        Picker(visual.bitrateLabel, selection: binding(\.maxBitrateKbps)) {
            ForEach(Self.bitratePresets, id: \.self) { kbps in
                Text(bitrateLabelText(kbps)).tag(kbps)
            }
        }
        .pickerStyle(.menu)
    }

    private var hdrPicker: some View {
        Picker(visual.hdrLabel, selection: binding(\.hdr)) {
            Text(visual.autoLabel).tag(StreamHdrPreference.auto)
            Text(visual.offLabel).tag(StreamHdrPreference.off)
        }
        .pickerStyle(.menu)
    }

    private var pacingPicker: some View {
        Picker(visual.pacingLabel, selection: binding(\.pacingMode)) {
            Text(visual.pacingLowestLabel).tag(ScreenFramePacingMode.lowestLatency)
            Text(visual.pacingBalancedLabel).tag(ScreenFramePacingMode.balanced)
            Text(visual.pacingSmoothLabel).tag(ScreenFramePacingMode.smooth)
        }
        .pickerStyle(.menu)
    }

    private var codecPicker: some View {
        Picker(visual.codecLabel, selection: binding(\.codec)) {
            Text(visual.autoLabel).tag(StreamCodecPreference.auto)
            ForEach(StreamCodecPreference.allCases.filter { $0 != .auto }, id: \.self) { codec in
                Text(codecDisplayLabel(codec)).tag(codec)
            }
        }
        .pickerStyle(.menu)
    }

    private var audioPicker: some View {
        Picker(visual.audioLabel, selection: binding(\.soundFormat)) {
            Text(visual.autoLabel).tag(StreamSoundFormatPreference.auto)
            Text(visual.audioStereoLabel).tag(StreamSoundFormatPreference.stereo)
            Text(visual.audio51Label).tag(StreamSoundFormatPreference.surround51)
            Text(visual.audio71Label).tag(StreamSoundFormatPreference.surround71)
        }
        .pickerStyle(.menu)
    }

    private func resolutionDisplayLabel(_ preset: StreamResolutionPreset) -> String {
        switch preset {
        case .auto: visual.autoLabel
        case .r4k: "4K"
        case .r1440p: "1440p"
        case .r1080p: "1080p"
        case .r720p: "720p"
        }
    }

    private func refreshDisplayLabel(_ preset: StreamRefreshPreset) -> String {
        preset == .auto ? visual.autoLabel : "\(preset.rawValue) Hz"
    }

    private func codecDisplayLabel(_ codec: StreamCodecPreference) -> String {
        switch codec {
        case .auto: visual.autoLabel
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .pyrowave: "PyroWave"
        }
    }

    private func bitrateLabelText(_ kbps: Int) -> String {
        if kbps == 0 {
            return visual.autoLabel
        }
        return "\(kbps / 1000) Mbps"
    }

    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<StreamQuickSettings, Value>) -> Binding<Value> {
        Binding(
            get: { visual.settings[keyPath: keyPath] },
            set: { nextValue in
                var updated = visual.settings
                updated[keyPath: keyPath] = nextValue
                onChange(updated)
            }
        )
    }
}

/// Pure view state for the `PcDetailPage` Power & Advanced card (D-98, D-99, D-101).
struct PcDetailAdvancedState: Equatable {
    let sectionTitle: String
    let protocolLabel: String
    let autoLabel: String
    let satelliteLabel: String
    let moonlightLabel: String
    let punktfunkLabel: String
    let showsProtocolPicker: Bool
    let availableProtocols: [HostProtocolKind]
    let preferredProtocol: HostProtocolKind?
    let macAddressLabel: String
    let macAddressPlaceholder: String
    let initialMacAddress: String
    let clipboardSyncLabel: String
    let clipboardSyncEnabled: Bool
    let swapCmdCtrlLabel: String
    let swapCmdCtrlEnabled: Bool
    let powerTitle: String
    let canSleep: Bool
    let sleepLabel: String
    let sleepConfirmTitle: String
    let sleepConfirmMessage: String
    let cancelLabel: String
}

/// Quiet `Stream quality` + `Advanced` + `Power` cards for `PcDetailPage`.
struct PcDetailStreamQualityCard: View {
    let visual: StreamQuickSettingsVisual
    let onChange: (StreamQuickSettings) -> Void
    let onReset: () -> Void

    @State private var expanded = false

    var body: some View {
        DisclosureGroup(visual.sectionTitle, isExpanded: $expanded) {
            StreamQuickSettingsForm(visual: visual, onChange: onChange, onReset: onReset)
                .padding(.top, DishSpace.s4)
        }
        .dishFont(.heading)
        .foregroundColor(DishTheme.onSurface)
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

struct PcDetailPowerAndAdvancedCard: View {
    let state: PcDetailAdvancedState
    let onSelectProtocol: (HostProtocolKind?) -> Void
    let onSaveMacAddress: (String) -> Void
    let onToggleClipboardSync: (Bool) -> Void
    let onToggleSwapCmdCtrl: (Bool) -> Void
    let onSleepPc: () -> Void

    @State private var macDraft: String
    @State private var confirmingSleep = false

    init(
        state: PcDetailAdvancedState,
        onSelectProtocol: @escaping (HostProtocolKind?) -> Void,
        onSaveMacAddress: @escaping (String) -> Void,
        onToggleClipboardSync: @escaping (Bool) -> Void,
        onToggleSwapCmdCtrl: @escaping (Bool) -> Void,
        onSleepPc: @escaping () -> Void
    ) {
        self.state = state
        self.onSelectProtocol = onSelectProtocol
        self.onSaveMacAddress = onSaveMacAddress
        self.onToggleClipboardSync = onToggleClipboardSync
        self.onToggleSwapCmdCtrl = onToggleSwapCmdCtrl
        self.onSleepPc = onSleepPc
        _macDraft = State(initialValue: state.initialMacAddress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.sectionTitle)
            if state.showsProtocolPicker {
                Picker(state.protocolLabel, selection: protocolBinding) {
                    Text(state.autoLabel).tag(HostProtocolKind?.none)
                    ForEach(state.availableProtocols, id: \.self) { proto in
                        Text(protocolDisplayLabel(proto)).tag(Optional(proto))
                    }
                }
                .pickerStyle(.menu)
            }
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(state.macAddressLabel)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                TextField(state.macAddressPlaceholder, text: $macDraft)
                    .textFieldStyle(.roundedBorder)
                    .dishFont(.monoDetail)
                    .onSubmit {
                        onSaveMacAddress(macDraft)
                    }
            }
            Toggle(state.clipboardSyncLabel, isOn: clipboardBinding)
            Toggle(state.swapCmdCtrlLabel, isOn: swapBinding)
            if state.canSleep {
                Divider().background(DishTheme.outline)
                HStack {
                    Text(state.powerTitle)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                    Spacer(minLength: 0)
                    Button(state.sleepLabel) {
                        confirmingSleep = true
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
        .confirmationDialog(state.sleepConfirmTitle, isPresented: $confirmingSleep, titleVisibility: .visible) {
            Button(state.cancelLabel, role: .cancel) {
                confirmingSleep = false
            }
            Button(state.sleepLabel, role: .destructive) {
                confirmingSleep = false
                onSleepPc()
            }
        } message: {
            Text(state.sleepConfirmMessage)
        }
    }

    private var protocolBinding: Binding<HostProtocolKind?> {
        Binding(get: { state.preferredProtocol }, set: { onSelectProtocol($0) })
    }

    private var clipboardBinding: Binding<Bool> {
        Binding(get: { state.clipboardSyncEnabled }, set: { onToggleClipboardSync($0) })
    }

    private var swapBinding: Binding<Bool> {
        Binding(get: { state.swapCmdCtrlEnabled }, set: { onToggleSwapCmdCtrl($0) })
    }

    private func protocolDisplayLabel(_ proto: HostProtocolKind) -> String {
        switch proto {
        case .satellite: state.satelliteLabel
        case .moonlight: state.moonlightLabel
        case .punktfunk: state.punktfunkLabel
        }
    }
}

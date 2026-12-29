// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// One controller under the inspector: its input as the host sees it and as
/// the pad sent it, motion and touch, the stick tests, and the feedback and
/// audio tests its path carries. Arms the inspector while shown and disarms
/// it on the way out, the mic meter with it.
struct InspectorPage: View {

    @Environment(ControllersStore.self) var controllers
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    let slotId: String

    private let words = L10n.app

    private var state: InspectorPageState {
        inspectorPageState(
            slotId: slotId,
            slots: controllers.slots,
            facts: diagnosticsStore.inspectorPageFacts,
            micPermitted: controllers.micPermitted
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let path = state.path {
                    InspectorPathSection(state: path, actions: pathActions)
                }
                liveInputSection
                motionSection
                stickTestsSection
                feedbackSection
                audioSection
                InspectorOutcomesSection(slotId: slotId, state: state.outcomes)
            }
            .dishReadingColumn()
        }
        .onAppear { settingsStore.pageAppeared(.inspector(slotId: slotId)) }
        .onDisappear { settingsStore.pageDisappeared(.inspector(slotId: slotId)) }
    }

    private var header: some View {
        Text(state.title)
            .dishFont(.body)
            .foregroundColor(DishTheme.onSurface)
    }

    private var pathActions: PadPathSection.Actions {
        PadPathSection.Actions(check: checkInput, pick: pickPath, helpSupport: helpSupport)
    }

    private func checkInput() {
        controllers.startInputCheck(slotId: slotId)
    }

    private func pickPath(_ source: InputSource) {
        controllers.pickInputPath(slotId: slotId, source)
    }

    private func helpSupport() {
        navigation.send(.push(helpSupportPage(forSlot: slotId, slots: controllers.slots, paths: controllers.detail.inputPaths)))
    }

    // MARK: - Live input

    private var liveInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: words.liveInput)
            InspectorCard {
                if let live = state.live {
                    liveInput(live)
                } else {
                    note(words.waitingForFirstReport)
                }
                note(words.inputAfterDeadZones)
            }
        }
    }

    private func liveInput(_ live: LiveInputState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(live.pressed)
                .dishFont(.mono)
                .foregroundColor(DishTheme.onSurface)
            factLine(words.leftStick, live.leftStick)
            factLine(words.rightStick, live.rightStick)
            triggerLine(words.leftTrigger, live.leftTrigger)
            triggerLine(words.rightTrigger, live.rightTrigger)
            Text(live.rate)
                .dishFont(.caption, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }

    private func triggerLine(_ label: String, _ trigger: TriggerReadoutState) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: 110, alignment: .leading)
            ProgressView(value: trigger.fraction)
                .tint(DishTheme.primary)
            Text(trigger.text)
                .dishFont(.mono, tabular: true)
                .foregroundColor(DishTheme.onSurface)
                .frame(minWidth: 48, alignment: .trailing)
        }
    }

    // MARK: - Motion and touch

    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: words.motionAndTouch)
            InspectorCard {
                monoLine(state.gyro)
                monoLine(state.accel)
                monoLine(state.touch)
                if let pointer = state.pointer {
                    monoLine(pointer)
                }
            }
        }
    }

    // MARK: - Stick tests

    private var stickTestsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: words.stickTests)
            InspectorCard {
                note(words.stickTestsReadRaw)
                HStack(spacing: 8) {
                    Button(words.driftTestButton) { diagnosticsStore.startStickTest(.drift) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    Button(words.rangeTestButton) { diagnosticsStore.startStickTest(.range) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                .disabled(!state.stickTestsEnabled)
                if let status = state.stickTestStatus {
                    monoLine(status)
                }
            }
        }
    }

    // MARK: - Feedback

    private var feedbackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: words.feedbackTests)
            InspectorCard {
                if let feedback = state.benches?.feedback {
                    note(feedback.note)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(feedback.rows) { row in
                            feedbackRow(row)
                        }
                    }
                    .disabled(!feedback.enabled)
                }
            }
        }
    }

    private func feedbackRow(_ row: BenchRowState) -> some View {
        HStack(alignment: .top, spacing: 8) {
            rowLabel(row.label)
            FlowLayout(spacing: DishSpace.s4) {
                ForEach(row.tests) { button in
                    Button(button.title) { diagnosticsStore.runFeedbackTest(button.test, slotId: slotId) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: words.audioTests)
            InspectorCard {
                if let audio = state.benches?.audio {
                    if let speaker = audio.speaker {
                        toneRow(speaker, play: playTestTone)
                    }
                    if let haptics = audio.haptics {
                        toneRow(haptics, play: playHapticsTone)
                    }
                    if let mic = audio.mic {
                        micRow(mic)
                    }
                    if let empty = audio.emptyNote {
                        note(empty)
                    }
                }
            }
        }
    }

    private func playTestTone() {
        diagnosticsStore.playTestTone(slotId: slotId)
    }

    private func playHapticsTone() {
        diagnosticsStore.playHapticsTone(slotId: slotId)
    }

    private func toneRow(_ row: ToneRowState, play: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            rowLabel(row.label)
            Button(words.playTone, action: play)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!row.enabled)
            if let note = row.note {
                Text(note)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: 0)
        }
    }

    private func micRow(_ row: MicRowState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                rowLabel(row.label)
                micButton(row.button)
                if let note = row.note {
                    Text(note)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
                Spacer(minLength: 0)
            }
            if let level = row.level {
                ProgressView(value: level)
                    .tint(DishTheme.primary)
            }
        }
    }

    @ViewBuilder
    private func micButton(_ button: MicTestButton) -> some View {
        switch button {
        case .stop:
            Button(words.stopWord) { diagnosticsStore.stopMicMeter(slotId: slotId) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        case let .start(enabled):
            Button(words.testMicrophone) { diagnosticsStore.startMicMeter(slotId: slotId) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!enabled)
        }
    }

    // MARK: - Pieces

    /// A bench row's name, in the readouts' label column.
    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(DishTheme.muted)
            .frame(width: 110, alignment: .leading)
    }

    private func factLine(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .dishFont(.mono)
                .foregroundColor(DishTheme.onSurface)
            Spacer(minLength: 0)
        }
    }

    private func monoLine(_ text: String) -> some View {
        Text(text)
            .dishFont(.mono)
            .foregroundColor(DishTheme.onSurface)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(DishTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

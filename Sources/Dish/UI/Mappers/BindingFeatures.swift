// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

struct BindingFeatureRow: Equatable {
    let title: String
    let items: [BindingGlyph]
    let destination: String

    var spoken: String {
        let values = items.isEmpty ? ["–"] : items.map(\.label)
        return ([title, destination] + values).joined(separator: ", ")
    }
}

struct BindingFeatures: Equatable {
    let sent: BindingFeatureRow
    let received: BindingFeatureRow

    init(to destination: String, sent: [BindingGlyph] = [], received: [BindingGlyph] = [], words: L10n) {
        self.sent = BindingFeatureRow(title: words.toPC, items: sent, destination: destination)
        self.received = BindingFeatureRow(title: words.fromPC, items: received, destination: destination)
    }
}

typealias BindingGlyph = ControllerTileVisual.SupportGlyph

func bindingFeatures(_ slot: ControllerSlot, inputs: HomeInputs, live: Bool, destination: String, words: L10n) -> BindingFeatures {
    guard live else { return BindingFeatures(to: destination, words: words) }
    let rows = featureMatrixRows(slot: slot, global: inputs.surface.forwarding, micPermitted: inputs.micPermitted, words: words)
    var sent = [BindingGlyph(id: "gamepad", symbol: "gamecontroller.fill", label: words.sticksAndButtons)]
    var received: [BindingGlyph] = []
    for row in rows where row.isActive {
        guard let item = bindingGlyph(row, slot: slot) else { continue }
        switch row.id {
        case .motion, .touchpad, .extendedButtons, .microphone: sent.append(item)
        case .rumble, .triggerRumble, .adaptiveTriggers, .lightbar, .playerLeds, .micMuteLed, .speaker, .hapticAudio: received.append(item)
        }
    }
    return BindingFeatures(to: destination, sent: sent, received: received, words: words)
}

private func bindingGlyph(_ row: FeatureMatrixRow, slot: ControllerSlot) -> BindingGlyph? {
    let symbol: String
    switch row.id {
    case .motion:
        guard slot.motionStatus?.effective != false else { return nil }
        symbol = "gyroscope"
    case .touchpad: symbol = "rectangle.and.hand.point.up.left"
    case .rumble: symbol = "waveform.path"
    case .triggerRumble:
        guard slot.hostProbe?.rumble == true else { return nil }
        symbol = "waveform"
    case .adaptiveTriggers: symbol = "dial.medium"
    case .lightbar: symbol = "lightbulb"
    case .playerLeds: symbol = "person.crop.circle"
    case .extendedButtons: symbol = "plus.rectangle.on.rectangle"
    case .micMuteLed:
        guard slot.audio?.micLed != nil else { return nil }
        symbol = "light.beacon.max"
    case .microphone:
        guard !slot.micMuted, let audio = slot.audio, audio.plan.capture, !audio.captureRefused else { return nil }
        symbol = "mic"
    case .speaker:
        guard let audio = slot.audio, audio.plan.speakerVoice, !audio.playbackRefused else { return nil }
        symbol = "speaker.wave.2"
    case .hapticAudio:
        guard let audio = slot.audio, audio.plan.hapticVoice, !audio.playbackRefused else { return nil }
        symbol = "waveform.path.ecg"
    }
    return BindingGlyph(id: String(describing: row.id), symbol: symbol, label: row.label)
}

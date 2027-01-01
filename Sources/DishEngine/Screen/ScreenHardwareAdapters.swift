// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Production CoreAudio HAL output device probe implementing `AudioOutputInfoProviding`.
package struct CoreAudioOutputInfoProvider: AudioOutputInfoProviding, Sendable {
    package init() {}

    package func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        ScreenAudioOutputUnit.currentOutputDeviceInfo()
    }

    package func maxOutputChannels() -> Int {
        ScreenAudioOutputUnit.probeMaxOutputChannels()
    }
}

/// The stereo output of a Mac nobody listens to: the composition root's default outside the app.
struct InertSoundOutput: AudioOutputInfoProviding {
    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        ScreenOutputDeviceInfo()
    }

    func maxOutputChannels() -> Int {
        ScreenMediaConstants.audioChannels
    }
}

/// Decodes nothing in hardware: the composition root's default outside the app.
struct InertDecoders: HardwareCapabilitiesProviding {
    func supportsAv1HardwareDecode() -> Bool {
        false
    }
}

extension ScreenAudioPlayer {
    /// Into nothing: the composition root's default outside the app.
    static func silent(channels: Int) -> ScreenAudioPlayer {
        ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: InertOutputRouteMonitor())
    }

    /// On this Mac's own output: its ring as wide as the device, whatever the sound asks for.
    static func onThisMac(channels: Int) -> ScreenAudioPlayer {
        ScreenAudioPlayer(
            channels: channels,
            outputFactory: { ScreenAudioOutputUnit(ring: $0) },
            routeMonitor: ScreenOutputRouteMonitor(),
            probedHardwareChannels: ScreenAudioOutputUnit.probeMaxOutputChannels()
        )
    }
}

/// Production macOS VideoToolbox hardware capability probe implementing `HardwareCapabilitiesProviding`.
package struct SystemHardwareCapabilitiesProvider: HardwareCapabilitiesProviding, Sendable {
    package init() {}

    package func supportsAv1HardwareDecode() -> Bool {
        ScreenViewerProbe.supportsAv1HardwareDecode()
    }
}

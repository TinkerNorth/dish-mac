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

extension ScreenAudioPlayer {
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

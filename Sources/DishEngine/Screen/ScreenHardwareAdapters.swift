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

/// Production macOS VideoToolbox hardware capability probe implementing `HardwareCapabilitiesProviding`.
package struct SystemHardwareCapabilitiesProvider: HardwareCapabilitiesProviding, Sendable {
    package init() {}

    package func supportsAv1HardwareDecode() -> Bool {
        ScreenViewerProbe.supportsAv1HardwareDecode()
    }
}

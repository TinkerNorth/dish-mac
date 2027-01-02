// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// The three hardware ports the screen subsystem uses: wake assertion, sound
/// output info, and audio player factory. Built from `HostHardware.screen` at
/// the composition root so screen types never depend on the full 13-member bag.
@MainActor
struct ScreenHardware {
    var wakeInhibitor: () -> any WakeInhibitor
    var soundOutput: any AudioOutputInfoProviding
    var soundPlayer: ScreenAudioPlayerFactory
}

/// What Dish takes from the Mac's own hardware. No member has a default, so one that is forgotten does
/// not compile; `AppContainer`'s own `init` names the real ones and nothing else does
/// (`TestIsolationTests`). Tests provide inert stand-ins from `Tests/DishEngineTests/Support`.
@MainActor
struct HostHardware {
    var controllers: [GCController]
    /// Tells of the controllers that come and go.
    var controllerNews: NotificationCenter
    var hidPads: any HidPadReading
    var hidCapture: any HidReportCapturing
    var hidCensus: any HidCensusReading
    var usbDescriptors: any UsbDescriptorReading
    var battery: @Sendable () -> PadBattery
    /// One for the keep-awake chain and one for the Play window: each holds and lets go on its own.
    var wakeInhibitor: () -> any WakeInhibitor
    var clamshell: any ClamshellStateReading
    var padAudio: AudioDependencies
    var decoders: any HardwareCapabilitiesProviding
    var soundOutput: any AudioOutputInfoProviding
    var soundPlayer: ScreenAudioPlayerFactory

    var screen: ScreenHardware {
        ScreenHardware(wakeInhibitor: wakeInhibitor, soundOutput: soundOutput, soundPlayer: soundPlayer)
    }
}

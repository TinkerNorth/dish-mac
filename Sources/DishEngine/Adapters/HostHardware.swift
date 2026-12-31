// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// What Dish takes from the Mac's own hardware. No member has a default, so one that is forgotten does
/// not compile; `AppContainer`'s own `init` names the real ones and nothing else does
/// (`TestIsolationTests`). Everyone else starts from `none`, which reaches no device.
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

    static var none: HostHardware {
        HostHardware(
            controllers: [],
            controllerNews: NotificationCenter(),
            hidPads: InertHidPadReader(),
            hidCapture: InertHidReportCapture(),
            hidCensus: InertHidCensus(),
            usbDescriptors: InertUsbDescriptorReader(),
            battery: { HostBattery.reading(from: nil) },
            wakeInhibitor: { InertWakeInhibitor() },
            clamshell: InertClamshellState(),
            padAudio: AudioDependencies(
                ports: InertAudioPorts(),
                functions: PadAudioFunctionSource(read: { [] }),
                permission: MicPermissionGate(read: { false }, ask: { $0(false) })
            ),
            decoders: InertDecoders(),
            soundOutput: InertSoundOutput(),
            soundPlayer: ScreenAudioPlayer.silent
        )
    }
}

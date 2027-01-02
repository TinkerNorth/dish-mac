// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Test-only inert hardware stand-ins and composition-root defaults moved out of
// production `Sources/DishEngine` (MAC-26 / R6) so production targets never
// ship test-only stand-ins and `AppContainer.init` cannot silently omit
// hardware or wake-packet ports.

import CoreAudio
import DishCore
import DishKernel
import Foundation
import GameController
@testable import DishEngine

struct InertWakePacketSender: WakePacketSending {
    func sendMagicPacket(macAddress _: String, ipAddress _: String) -> Bool {
        false
    }
}

struct InertAudioPorts: AudioPortFactory {
    func makeOutput(device _: AudioObjectID, channels _: Int, render _: @escaping AudioRender) -> AudioOutputPort? {
        nil
    }

    func makeInput(device _: AudioObjectID, channels _: Int, capture _: @escaping AudioCapture) -> AudioInputPort? {
        nil
    }
}

final class InertHidCensus: HidCensusReading {
    func start(changed _: @escaping () -> Void) {}

    func stop() {}

    func devices() -> [HidDeviceFacts] {
        []
    }
}

final class InertHidPadReader: HidPadReading {
    init() {}

    func start(wiring _: HidPadWiring, events _: HidPadEvents) {}

    func release(slotId _: String) {}

    func claim(slotId _: String) {}

    func unclaim(slotId _: String) {}
}

final class InertHidReportCapture: HidReportCapturing {
    init() {}

    func start(target _: SupportTarget, events _: HidCaptureEvents) {}

    func stop() {}

    func drain() -> [[UInt8]] {
        []
    }

    func restReports() -> [TimedReport] {
        []
    }
}

final class InertUsbDescriptorReader: UsbDescriptorReading {
    func rawDescriptors(ofUsbDevice _: UInt64) -> UsbRawDescriptors? {
        nil
    }
}

struct InertSoundOutput: AudioOutputInfoProviding {
    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        ScreenOutputDeviceInfo()
    }

    func maxOutputChannels() -> Int {
        ScreenMediaConstants.audioChannels
    }
}

struct InertDecoders: HardwareCapabilitiesProviding {
    func supportsAv1HardwareDecode() -> Bool {
        false
    }
}

final class InertOutputRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}

    func stop() {}
}

final class InertClamshellState: ClamshellStateReading {
    func lidIsClosed() -> Bool {
        false
    }
}

final class InertWakeInhibitor: WakeInhibitor {
    let held = KeepAwakeReach.none

    func hold(_: KeepAwakeReach, reason _: String) {}

    func release() {}
}

extension ScreenAudioPlayer {
    /// Into nothing: test-only stand-in reaching no CoreAudio device.
    static func silent(channels: Int) -> ScreenAudioPlayer {
        ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: InertOutputRouteMonitor())
    }
}

extension ScreenHardware {
    static var none: ScreenHardware {
        ScreenHardware(
            wakeInhibitor: { InertWakeInhibitor() },
            soundOutput: InertSoundOutput(),
            soundPlayer: ScreenAudioPlayer.silent
        )
    }

    static func only(_ handIn: (inout ScreenHardware) -> Void) -> ScreenHardware {
        var hardware = none
        handIn(&hardware)
        return hardware
    }
}

extension HostHardware {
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

@MainActor
extension AppContainer {
    /// Test-only convenience initializer supplying inert hardware and wake-packet defaults.
    convenience init(
        store: ConnectionStore,
        lifecycle: LifecycleSignals = .none,
        defaults: UserDefaults,
        hardware: HostHardware = .none,
        manifestGateway: ManifestGateway? = nil,
        appVersion: String = "0.0.0",
        crashLog: CrashLog = CrashLog(url: URL(fileURLWithPath: "/dev/null")),
        crashUploader: CrashUploader? = nil,
        moonlight: MoonlightConnectionManager? = nil,
        discovery: WifiConnectionManager.DiscoveryPaths = .none,
        approvalPolling: WifiConnectionManager.ApprovalPolling = .standard,
        controllerDbGateway: ControllerDbGateway? = nil,
        controllerDbCache: ControllerDbCache? = nil,
        machine: HostMachine = .current(),
        deviceConditions: DeviceConditionsReading = .none,
        loginItem: (any LoginItemGateway)? = nil,
        nowPlaying: (any ScreenNowPlayingGateway)? = nil,
        libraryMetadataStore: LibraryMetadataStore? = nil,
        clock: any ClockPort = SystemClock(),
        ticker: any MainActorTicker = TimerTicker()
    ) {
        self.init(
            store: store,
            lifecycle: lifecycle,
            defaults: defaults,
            hardware: hardware,
            manifestGateway: manifestGateway,
            appVersion: appVersion,
            crashLog: crashLog,
            crashUploader: crashUploader,
            moonlight: moonlight,
            discovery: discovery,
            approvalPolling: approvalPolling,
            controllerDbGateway: controllerDbGateway,
            controllerDbCache: controllerDbCache,
            machine: machine,
            deviceConditions: deviceConditions,
            loginItem: loginItem,
            nowPlaying: nowPlaying,
            libraryMetadataStore: libraryMetadataStore,
            wakeSender: InertWakePacketSender(),
            clock: clock,
            ticker: ticker
        )
    }
}

@MainActor
extension InputPaths {
    /// Test-only convenience initializer supplying inert HID reader and capture defaults.
    convenience init(
        choices: UsbPathChoiceStore,
        remaps: JoystickRemapStore,
        reader: HidPadReading = InertHidPadReader(),
        scheduler: InputPathScheduler,
        clockMs: @escaping () -> Int64 = uptimeMs,
        controllerIndex: ControllerIndex = ControllerIndex(BundledControllerDb.empty, source: .bundled)
    ) {
        self.init(
            choices: choices,
            remaps: remaps,
            reader: reader,
            capture: InertHidReportCapture(),
            scheduler: scheduler,
            clockMs: clockMs,
            controllerIndex: controllerIndex
        )
    }
}

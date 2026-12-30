// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import GameController
import XCTest
@testable import DishEngine

/// The composition root owns the app's one ticker: whatever a page, a pad or
/// a host starts, a test that hands the container its own ticker drives it.
@MainActor
final class AppContainerTickerTests: XCTestCase {

    func testEveryMainActorTimerRunsOnTheContainersTicker() throws {
        let suite = "dish.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        UpdatePreferenceStore(defaults: defaults).setChecksEnabled(false)
        let ticker = ManualTicker()
        let container = AppContainer(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
            defaults: defaults,
            audioDependencies: AudioDependencies(
                ports: FakeAudioPorts(),
                functions: PadAudioFunctionSource(read: { [] }),
                permission: MicPermissionGate(read: { true }, ask: { $0(true) })
            ),
            hidCensus: FakeHidCensus(),
            discovery: WifiConnectionManager.DiscoveryPaths(scan: { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) }),
            ticker: ticker
        )
        for (timer, start) in timerStarts(container.runtime) {
            let before = ticker.activeCount
            start()
            XCTAssertGreaterThan(ticker.activeCount, before, "\(timer) runs on a ticker of its own")
        }
        container.shutdown()
    }

    /// What arms each timer, the way its owner does.
    private func timerStarts(_ runtime: EngineRuntime) -> [(timer: String, start: () -> Void)] {
        let server = DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den")
        let connecting = WifiConnection(id: server.id, server: server)
        connecting.markConnecting()
        let controller = GCController.withExtendedGamepad()
        return [
            ("the telemetry", { runtime.telemetry.show() }),
            ("the diagnostics", { runtime.diagnostics.start() }),
            ("the inspector", { runtime.inspector.arm("pad") }),
            ("the update clock", { runtime.updates.clock.show() }),
            ("the scheduled update check", { runtime.prefs.updates.setChecksEnabled(true) }),
            ("the activity", { runtime.wakePipeline.activity.start() }),
            ("the battery", { runtime.input.batteryMonitor.startBatteryTimer(deviceId: "pad", controller: controller, showsSlot: true) }),
            ("the host telemetry", {
                runtime.wifi.retry[server.id] = SatelliteRetryState(attempt: 1, nextRetryAtMs: WifiConnectionManager.nowMs() + 60000)
                runtime.wifi.register(connecting)
            }),
            ("the binding budget", { runtime.bindingWatch.begin(sources: [], onEvent: { _ in }) }),
            ("the support capture", { runtime.input.paths.support.begin(deviceKey: "057e:2019") }),
            ("the bench", { runtime.bench.run(.rumble(.strong), slotId: "pad") }),
            ("the microphone meter", {
                runtime.audio.engine.apply([Self.microphone])
                _ = runtime.audio.engine.startMicMeter(for: "pad", ended: {})
            })
        ]
    }

    private static let microphone = AudioBinding(
        slotId: "pad",
        connection: nil,
        controllerIndex: 0,
        route: PadAudioFunction(
            device: AudioDeviceFacts(id: 7, uid: "ds", name: "DualSense", isUSB: true, inputChannels: 1, outputChannels: 4),
            family: .dualSense
        ),
        facts: audioFacts(
            route: nil,
            preferences: SlotPreferences(),
            host: .none,
            live: false,
            permitted: true,
            muted: false
        )
    )
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// MSG_BATTERY is a fixed 30 s cadence; the first sample waits for controller-add to settle.
let kBatteryPollIntervalSec = 30
let kBatteryFirstReportDelaySec = 1
/// `GCDeviceBattery` has no change notification, so charging transitions use a 3 s watch while streaming.
let kBatteryStateWatchIntervalSec = 3

/// Owns per-controller battery heartbeat timers, streaming-gated 3 s charging-state
/// watches, and off-main IOKit host-battery reads extracted from `GameControllerInput`.
@MainActor
final class ControllerBatteryMonitor {

    private let processor: GamepadInputProcessor
    private let hostBattery: @Sendable () -> PadBattery
    let batteryWorkQueue = DispatchQueue(label: "dish.battery.iokit", qos: .utility)

    var batteryTimers: [String: DispatchSourceTimer] = [:]
    var batteryStateTimers: [String: DispatchSourceTimer] = [:]
    var streamingActive = false
    var lastBatteryStatusRaw: [String: UInt8] = [:]

    var isSlotPresent: (String) -> Bool = { _ in false }
    var onShowBattery: (BatteryReading, String) -> Void = { _, _ in }

    init(processor: GamepadInputProcessor, hostBattery: @escaping @Sendable () -> PadBattery) {
        self.processor = processor
        self.hostBattery = hostBattery
    }

    func startBatteryTimer(deviceId: String, controller: GCController, showsSlot: Bool) {
        cancelBatteryTimers(deviceId)
        guard showsSlot else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let delay: DispatchTime = .now() + .seconds(kBatteryFirstReportDelaySec)
        timer.schedule(deadline: delay, repeating: .seconds(kBatteryPollIntervalSec), leeway: .seconds(2))
        timer.setEventHandler { [weak self, weak controller] in
            guard let self, let controller else { return }
            emitBattery(deviceId: deviceId, controller: controller, force: true)
        }
        timer.resume()
        batteryTimers[deviceId] = timer
        if streamingActive {
            startBatteryStateWatch(deviceId: deviceId, controller: controller)
        }
    }

    func startDirectBatteryHeartbeat(_ slotId: String, lane: HidPadLane) {
        cancelBatteryTimers(slotId)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .seconds(kBatteryFirstReportDelaySec),
            repeating: .seconds(kBatteryPollIntervalSec),
            leeway: .seconds(2)
        )
        timer.setEventHandler { [weak self, weak lane] in
            MainActor.assumeIsolated { self?.beatDirectBattery(slotId, lane: lane) }
        }
        timer.resume()
        batteryTimers[slotId] = timer
    }

    func setStreamingActive(_ active: Bool, controllersById: [String: GCController]) {
        guard streamingActive != active else { return }
        streamingActive = active
        if active {
            for (deviceId, controller) in controllersById where batteryTimers[deviceId] != nil && batteryStateTimers[deviceId] == nil {
                startBatteryStateWatch(deviceId: deviceId, controller: controller)
            }
        } else {
            for timer in batteryStateTimers.values {
                timer.cancel()
            }
            batteryStateTimers.removeAll()
        }
    }

    func cancelBatteryTimers(_ deviceId: String) {
        batteryTimers.removeValue(forKey: deviceId)?.cancel()
        batteryStateTimers.removeValue(forKey: deviceId)?.cancel()
    }

    func forgetStatus(_ deviceId: String) {
        cancelBatteryTimers(deviceId)
        lastBatteryStatusRaw.removeValue(forKey: deviceId)
    }

    func emitBattery(deviceId: String, controller: GCController, force: Bool) {
        let own = controller.battery.flatMap {
            GameControllerProfileMapper.controllerBattery(level: $0.batteryLevel, state: $0.batteryState)
        }
        readHostBattery { [weak self] host in self?.forwardBattery(deviceId: deviceId, own: own, host: host, force: force) }
    }

    func beatDirectBattery(_ slotId: String, lane: HidPadLane?) {
        sendDirectBattery(slotId, own: lane?.latestBattery)
    }

    func directBatteryChanged(_ slotId: String, _ battery: PadBattery) {
        guard isSlotPresent(slotId) else { return }
        onShowBattery(batteryReading(battery), slotId)
        sendDirectBattery(slotId, own: battery)
    }

    func forwardBattery(deviceId: String, own: PadBattery?, host: PadBattery, force: Bool) {
        onShowBattery(batteryReading(own ?? host), deviceId)
        let sent = lowestBattery(pad: own, host: host)
        let statusMoved = lastBatteryStatusRaw[deviceId] != sent.status.rawValue
        guard force || statusMoved else { return }
        lastBatteryStatusRaw[deviceId] = sent.status.rawValue
        processor.publishBattery(deviceId: deviceId, level: sent.level, statusRaw: sent.status.rawValue)
    }

    private func startBatteryStateWatch(deviceId: String, controller: GCController) {
        let watch = DispatchSource.makeTimerSource(queue: .main)
        watch.schedule(
            deadline: .now() + .seconds(kBatteryFirstReportDelaySec + kBatteryStateWatchIntervalSec),
            repeating: .seconds(kBatteryStateWatchIntervalSec),
            leeway: .milliseconds(500)
        )
        watch.setEventHandler { [weak self, weak controller] in
            guard let self, let controller else { return }
            emitBattery(deviceId: deviceId, controller: controller, force: false)
        }
        watch.resume()
        batteryStateTimers[deviceId] = watch
    }

    private func sendDirectBattery(_ slotId: String, own: PadBattery?) {
        readHostBattery { [weak self] host in self?.publishDirectBattery(slotId, own: own, host: host) }
    }

    private func publishDirectBattery(_ slotId: String, own: PadBattery?, host: PadBattery) {
        guard isSlotPresent(slotId) else { return }
        let sent = lowestBattery(pad: own, host: host)
        processor.publishBattery(deviceId: slotId, level: sent.level, statusRaw: sent.status.rawValue)
    }

    private func readHostBattery(_ deliver: @escaping @MainActor @Sendable (PadBattery) -> Void) {
        let read = hostBattery
        batteryWorkQueue.async {
            let host = read()
            Task { @MainActor in deliver(host) }
        }
    }
}

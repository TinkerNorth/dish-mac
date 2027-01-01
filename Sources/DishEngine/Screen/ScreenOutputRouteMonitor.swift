// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// CoreAudio output-route monitor detecting headphone unplug or output-device
// loss so Dish stops PC sound with `{"audio":"none"}` instead of blasting
// built-in speakers or auto-returning sound to a TV (contract §The sound's route).

import CoreAudio
import Foundation

/// Seam so unit tests can simulate headphone unplug / device death deterministically.
protocol ScreenOutputRouteMonitoring: AnyObject {
    func start(onOutputLost: @escaping @Sendable () -> Void)
    func stop()
}

/// Watches nothing: the composition root's default outside the app.
final class InertOutputRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}

    func stop() {}
}

/// Queue-confined CoreAudio listener handles owned independently of the outer
/// `ScreenOutputRouteMonitor` so `stop()` and `deinit` always remove every
/// registered listener block even if the monitor deallocates immediately.
private final class RouteMonitorState: @unchecked Sendable {
    var defaultListener: AudioObjectPropertyListenerBlock?
    var deviceAliveListener: AudioObjectPropertyListenerBlock?
    var deviceJackListener: AudioObjectPropertyListenerBlock?
    var watchedDevice: AudioDeviceID = kAudioObjectUnknown
    var watchedWasExternal = false
    var onOutputLost: (@Sendable () -> Void)?

    func stopOnQueue(queue: DispatchQueue) {
        removeDeviceListenersOnQueue(queue: queue)
        if let listener = defaultListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                queue,
                listener
            )
            defaultListener = nil
        }
        watchedDevice = kAudioObjectUnknown
        watchedWasExternal = false
        onOutputLost = nil
    }

    func removeDeviceListenersOnQueue(queue: DispatchQueue) {
        let device = watchedDevice
        guard device != kAudioObjectUnknown else { return }
        if let block = deviceAliveListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &addr, queue, block)
            deviceAliveListener = nil
        }
        if let block = deviceJackListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyJackIsConnected,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &addr, queue, block)
            deviceJackListener = nil
        }
    }
}

/// Watches CoreAudio's default output device, its alive flag, and its
/// headphone-jack / data-source state. Fires `onOutputLost` when an active
/// output dies or unplugs to built-in speakers.
final class ScreenOutputRouteMonitor: ScreenOutputRouteMonitoring, @unchecked Sendable {

    private let queue = DispatchQueue(label: "dish.screen.outputRoute", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let generation = AtomicInt(0)
    private let state = RouteMonitorState()

    init() {}

    deinit {
        _ = generation.incrementAndGet()
        let state = state
        let queue = queue
        queue.async {
            state.stopOnQueue(queue: queue)
        }
    }

    func start(onOutputLost: @escaping @Sendable () -> Void) {
        let token = generation.incrementAndGet()
        queue.async { [weak self] in
            guard let self, generation.get() == token else { return }
            state.stopOnQueue(queue: queue)
            state.onOutputLost = onOutputLost
            let device = Self.currentDefaultOutputDevice()
            state.watchedDevice = device
            state.watchedWasExternal = Self.isExternalOrHeadphoneOutput(device)
            installSystemListenerOnQueue()
            installDeviceListenersOnQueue(device: device)
        }
    }

    func stop() {
        let token = generation.incrementAndGet()
        let state = state
        let queue = queue
        queue.async { [weak self] in
            if let self, generation.get() != token {
                return
            }
            state.stopOnQueue(queue: queue)
        }
    }

    // MARK: - Queue-confined CoreAudio registration

    private func installSystemListenerOnQueue() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDefaultDeviceChangedOnQueue()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            queue,
            block
        )
        if status == noErr {
            state.defaultListener = block
        }
    }

    private func installDeviceListenersOnQueue(device: AudioDeviceID) {
        guard device != kAudioObjectUnknown else { return }
        var aliveAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDeviceAliveChangedOnQueue()
        }
        if AudioObjectAddPropertyListenerBlock(device, &aliveAddr, queue, aliveBlock) == noErr {
            state.deviceAliveListener = aliveBlock
        }

        var jackAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyJackIsConnected,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(device, &jackAddr) {
            let jackBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleJackChangedOnQueue()
            }
            if AudioObjectAddPropertyListenerBlock(device, &jackAddr, queue, jackBlock) == noErr {
                state.deviceJackListener = jackBlock
            }
        }
    }

    /// Returns true only for removable personal/headphone transports where an unplug should
    /// halt PC sound to avoid playing over built-in speakers. HDMI and DisplayPort are
    /// excluded because TV/monitor/AVR mode switches and EDID renegotiations transiently
    /// bounce the display audio route.
    package static func isRemovableHeadphoneTransport(_ transport: UInt32) -> Bool {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE,
             kAudioDeviceTransportTypeUSB,
             kAudioDeviceTransportTypeAirPlay:
            true
        default:
            false
        }
    }

    package static func isDisplayAudioTransport(_ transport: UInt32) -> Bool {
        transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort
    }

    /// External -> External switches (e.g. AirPods -> USB DAC or Headphones -> HDMI AVR)
    /// NEVER silence audio (`APP-EDGE-15`); only unplugging from an external/headphone
    /// device and landing on built-in speakers triggers the privacy stop.
    package static func shouldStopOnDefaultDeviceChange(
        previousChanged: Bool,
        previousWasExternal: Bool,
        previousWasDisplay: Bool,
        previousAlive: Bool,
        hasNextDevice: Bool,
        nextIsExternal: Bool = false,
        nextIsDisplay: Bool = false
    ) -> Bool {
        guard hasNextDevice else { return true }
        guard previousChanged else { return false }
        if previousWasDisplay {
            return false
        }
        let landedOnBuiltIn = !nextIsExternal && !nextIsDisplay
        guard landedOnBuiltIn else { return false }
        return !previousAlive || previousWasExternal
    }

    package static func shouldStopOnDeviceAliveLost(
        wasDisplay: Bool,
        hasNextDevice: Bool
    ) -> Bool {
        guard hasNextDevice else { return true }
        return !wasDisplay
    }

    private func handleDefaultDeviceChangedOnQueue() {
        let previous = state.watchedDevice
        let previousWasExternal = state.watchedWasExternal
        let previousWasDisplay = Self.isDisplayAudioOutput(previous)
        let next = Self.currentDefaultOutputDevice()
        let nextIsExternal = Self.isExternalOrHeadphoneOutput(next)
        let nextIsDisplay = Self.isDisplayAudioOutput(next)
        state.removeDeviceListenersOnQueue(queue: queue)
        state.watchedDevice = next
        state.watchedWasExternal = nextIsExternal
        installDeviceListenersOnQueue(device: next)

        let lostOutput = Self.shouldStopOnDefaultDeviceChange(
            previousChanged: previous != kAudioObjectUnknown && previous != next,
            previousWasExternal: previousWasExternal,
            previousWasDisplay: previousWasDisplay,
            previousAlive: previous != kAudioObjectUnknown && Self.isDeviceAlive(previous),
            hasNextDevice: next != kAudioObjectUnknown,
            nextIsExternal: nextIsExternal,
            nextIsDisplay: nextIsDisplay
        )
        if lostOutput {
            state.onOutputLost?()
        }
    }

    private func handleDeviceAliveChangedOnQueue() {
        guard state.watchedDevice != kAudioObjectUnknown, !Self.isDeviceAlive(state.watchedDevice) else { return }
        let wasDisplay = Self.isDisplayAudioOutput(state.watchedDevice)
        let hasNext = Self.currentDefaultOutputDevice() != kAudioObjectUnknown
        if Self.shouldStopOnDeviceAliveLost(wasDisplay: wasDisplay, hasNextDevice: hasNext) {
            state.onOutputLost?()
        }
    }

    private func handleJackChangedOnQueue() {
        guard state.watchedDevice != kAudioObjectUnknown else { return }
        if Self.isJackDisconnected(state.watchedDevice) {
            state.onOutputLost?()
        }
    }

    // MARK: - CoreAudio queries

    private static func currentDefaultOutputDevice() -> AudioDeviceID {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &device
        )
        return status == noErr ? device : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func isDeviceAlive(_ device: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    private static func isJackDisconnected(_ device: AudioDeviceID) -> Bool {
        var connected: UInt32 = 1
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyJackIsConnected,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &connected) == noErr else { return false }
        return connected == 0
    }

    private static func transportType(_ device: AudioDeviceID) -> UInt32? {
        guard device != kAudioObjectUnknown else { return nil }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport) == noErr else { return nil }
        return transport
    }

    private static func isDisplayAudioOutput(_ device: AudioDeviceID) -> Bool {
        guard let transport = transportType(device) else { return false }
        return isDisplayAudioTransport(transport)
    }

    private static func isExternalOrHeadphoneOutput(_ device: AudioDeviceID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        if let transport = transportType(device), isRemovableHeadphoneTransport(transport) {
            return true
        }
        var jackAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyJackIsConnected,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(device, &jackAddr) {
            var connected: UInt32 = 0
            var jackSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &jackAddr, 0, nil, &jackSize, &connected) == noErr, connected != 0 {
                return true
            }
        }
        return false
    }
}

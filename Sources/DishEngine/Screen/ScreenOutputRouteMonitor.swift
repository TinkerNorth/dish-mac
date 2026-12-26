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

/// Watches CoreAudio's default output device, its alive flag, and its
/// headphone-jack / data-source state. Fires `onOutputLost` when an active
/// output dies or unplugs to built-in speakers.
final class ScreenOutputRouteMonitor: ScreenOutputRouteMonitoring, @unchecked Sendable {

    private let queue = DispatchQueue(label: "dish.screen.outputRoute", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let generation = AtomicInt(0)
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var deviceAliveListener: AudioObjectPropertyListenerBlock?
    private var deviceJackListener: AudioObjectPropertyListenerBlock?
    private var watchedDevice: AudioDeviceID = kAudioObjectUnknown
    private var watchedWasExternal = false
    private var onOutputLost: (@Sendable () -> Void)?

    init() {}

    deinit {
        _ = generation.incrementAndGet()
    }

    func start(onOutputLost: @escaping @Sendable () -> Void) {
        let token = generation.incrementAndGet()
        queue.async { [weak self] in
            guard let self, generation.get() == token else { return }
            stopOnQueue()
            self.onOutputLost = onOutputLost
            let device = Self.currentDefaultOutputDevice()
            watchedDevice = device
            watchedWasExternal = Self.isExternalOrHeadphoneOutput(device)
            installSystemListenerOnQueue()
            installDeviceListenersOnQueue(device: device)
        }
    }

    func stop() {
        let token = generation.incrementAndGet()
        queue.async { [weak self] in
            guard let self, generation.get() == token else { return }
            stopOnQueue()
        }
    }

    // MARK: - Queue-confined CoreAudio registration

    private func stopOnQueue() {
        removeDeviceListenersOnQueue()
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
        onOutputLost = nil
    }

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
            defaultListener = block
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
            deviceAliveListener = aliveBlock
        }

        var jackAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyJackIsConnected,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(device, &jackAddr) {
            let jackBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleJackChangedOnQueue()
            }
            if AudioObjectAddPropertyListenerBlock(device, &jackAddr, queue, jackBlock) == noErr {
                deviceJackListener = jackBlock
            }
        }
    }

    private func removeDeviceListenersOnQueue() {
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
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &addr, queue, block)
            deviceJackListener = nil
        }
    }

    private func handleDefaultDeviceChangedOnQueue() {
        let previous = watchedDevice
        let previousWasExternal = watchedWasExternal
        let next = Self.currentDefaultOutputDevice()
        removeDeviceListenersOnQueue()
        watchedDevice = next
        watchedWasExternal = Self.isExternalOrHeadphoneOutput(next)
        installDeviceListenersOnQueue(device: next)

        let lostOutput = next == kAudioObjectUnknown
            || (previous != kAudioObjectUnknown && previous != next && (!Self.isDeviceAlive(previous) || previousWasExternal))
        if lostOutput {
            onOutputLost?()
        }
    }

    private func handleDeviceAliveChangedOnQueue() {
        guard watchedDevice != kAudioObjectUnknown else { return }
        if !Self.isDeviceAlive(watchedDevice) {
            onOutputLost?()
        }
    }

    private func handleJackChangedOnQueue() {
        guard watchedDevice != kAudioObjectUnknown else { return }
        if Self.isJackDisconnected(watchedDevice) {
            onOutputLost?()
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
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &connected) == noErr else { return false }
        return connected == 0
    }

    private static func isExternalOrHeadphoneOutput(_ device: AudioDeviceID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport) == noErr {
            switch transport {
            case kAudioDeviceTransportTypeBluetooth,
                 kAudioDeviceTransportTypeBluetoothLE,
                 kAudioDeviceTransportTypeUSB,
                 kAudioDeviceTransportTypeDisplayPort,
                 kAudioDeviceTransportTypeHDMI,
                 kAudioDeviceTransportTypeAirPlay:
                return true
            default:
                break
            }
        }
        var jackAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyJackIsConnected,
            mScope: kAudioDevicePropertyScopeOutput,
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

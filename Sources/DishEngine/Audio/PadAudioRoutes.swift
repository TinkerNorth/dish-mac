// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Which pad owns which audio function. Core Audio names a device after the
// pad's product string and nothing ties it to a GameController object, so
// the match is by family, and only an unambiguous one counts: exactly one
// pad of the family and exactly one function of it. Two DualSenses on USB
// would route the wrong voice half the time, so they route nothing, and the
// reason is kept for the diagnostics, as dish-android keeps it.

import CoreAudio
import DishKernel
import Foundation

/// Why a pad has no audio route, when it has none.
package enum AudioRouteVerdict: Hashable {
    case routed
    /// The pad's family has no audio of its own that a Mac could route.
    case familyWithoutAudio
    /// A PlayStation pad whose USB audio function is absent: on Bluetooth,
    /// or not plugged in yet.
    case noAudioFunction
    /// More than one pad of the family is attached.
    case padNameShared
    /// More than one audio function of the family is present.
    case endpointNameShared
}

/// A pad's slot as the matcher reads it.
package struct AudioRouteCandidate: Equatable {
    package let slotId: String
    package let family: PadFamily

    package init(slotId: String, family: PadFamily) {
        self.slotId = slotId
        self.family = family
    }
}

package struct PadAudioRoute: Equatable {
    package let verdict: AudioRouteVerdict
    package let function: PadAudioFunction?

    package init(verdict: AudioRouteVerdict, function: PadAudioFunction?) {
        self.verdict = verdict
        self.function = function
    }
}

/// Every attached pad's route, by slot id.
package func padAudioRoutes(pads: [AudioRouteCandidate], functions: [PadAudioFunction]) -> [String: PadAudioRoute] {
    Dictionary(uniqueKeysWithValues: pads.map { pad in
        (pad.slotId, padAudioRoute(for: pad, among: pads, functions: functions))
    })
}

func padAudioRoute(for pad: AudioRouteCandidate, among pads: [AudioRouteCandidate], functions: [PadAudioFunction]) -> PadAudioRoute {
    let family = pad.family
    let siblings = pads.filter { $0.family == family }
    let candidates = functions.filter { $0.family == family }
    guard family == .dualSense || family == .dualShock4 else { return PadAudioRoute(verdict: .familyWithoutAudio, function: nil) }
    guard !candidates.isEmpty else { return PadAudioRoute(verdict: .noAudioFunction, function: nil) }
    guard siblings.count == 1 else { return PadAudioRoute(verdict: .padNameShared, function: nil) }
    guard candidates.count == 1, let function = candidates.first else { return PadAudioRoute(verdict: .endpointNameShared, function: nil) }
    return PadAudioRoute(verdict: .routed, function: function)
}

/// The HAL's pad audio functions, re-read whenever the device list changes.
/// `refresh` is the one reader; the listener only triggers it. In production
/// (`asyncEnumeration: true`), CoreAudio HAL queries run off `@MainActor` on a
/// utility queue so launch and device hot-plug never block the UI thread.
@MainActor
package final class PadAudioFunctionSource: StateSource<[PadAudioFunction]> {

    private let syncRead: (() -> [AudioDeviceFacts])?
    private let asyncRead: (@Sendable () -> [AudioDeviceFacts])?
    private let queue = DispatchQueue(label: "com.tinkernorth.dish.audio-devices", qos: .utility)
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var refreshGeneration = 0

    /// Synchronous initializer used by tests injecting fake device lists.
    package init(read: @escaping () -> [AudioDeviceFacts] = CoreAudioDeviceCatalog.devices) {
        syncRead = read
        asyncRead = nil
        super.init(initial: padAudioFunctions(in: read()))
    }

    /// Background-enumerating initializer used in production so CoreAudio HAL
    /// queries never block `@MainActor` during launch or device hot-plug.
    package init(asyncRead: @escaping @Sendable () -> [AudioDeviceFacts]) {
        syncRead = nil
        self.asyncRead = asyncRead
        super.init(initial: [])
    }

    package func refresh() {
        if let syncRead {
            setState(padAudioFunctions(in: syncRead()))
        } else {
            refreshInBackground()
        }
    }

    override package func start() {
        listen()
        if asyncRead != nil {
            refreshInBackground()
        }
    }

    override package func stop() {
        refreshGeneration &+= 1
        unlisten()
    }

    private func refreshInBackground() {
        guard let reader = asyncRead else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        queue.async { [weak self] in
            let functions = padAudioFunctions(in: reader())
            Task { @MainActor [weak self] in
                guard let self, refreshGeneration == generation else { return }
                setState(functions)
            }
        }
    }

    private var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private func listen() {
        guard listenerBlock == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            .main,
            block
        )
        if status == noErr {
            listenerBlock = block
        }
    }

    private func unlisten() {
        guard let block = listenerBlock else { return }
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            .main,
            block
        )
        listenerBlock = nil
    }
}

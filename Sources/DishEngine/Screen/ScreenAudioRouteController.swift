// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Owns PC sound-alone state, local mute, Now Playing integration, background
/// sound-ended toast delivery/expiration, and injected CoreAudio output device info.
@MainActor
package final class ScreenAudioRouteController {

    package private(set) var menuBarSound = MenuBarSoundFacts()
    package private(set) var pendingSoundEndedToast: SoundEndedMessage?
    package var userLocalSoundMuted = false
    package var pausedSoundConnectionId: String?
    package private(set) var isAppActive = true

    private let nowPlaying: any ScreenNowPlayingGateway
    private let audioOutputInfo: any AudioOutputInfoProviding
    private let clock: any ClockPort
    private var pendingSoundEndedToastAt: Date?
    private var lastNotifiedEndedEpoch: [String: UInt32] = [:]

    package init(
        nowPlaying: any ScreenNowPlayingGateway = NoopScreenNowPlayingGateway(),
        audioOutputInfo: any AudioOutputInfoProviding = CoreAudioOutputInfoProvider(),
        clock: any ClockPort = SystemClock()
    ) {
        self.nowPlaying = nowPlaying
        self.audioOutputInfo = audioOutputInfo
        self.clock = clock
    }

    package func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        audioOutputInfo.currentOutputDeviceInfo()
    }

    package func maxOutputChannels() -> Int {
        audioOutputInfo.maxOutputChannels()
    }

    package func resetForStop() {
        userLocalSoundMuted = false
        pausedSoundConnectionId = nil
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
    }

    package func setAppActive(_ active: Bool, deliverToast: (SoundEndedMessage) -> Void) {
        isAppActive = active
        if active, let toast = pendingSoundEndedToast {
            let expired = pendingSoundEndedToastAt.map { clock.now().timeIntervalSince($0) >= 600 } ?? false
            pendingSoundEndedToast = nil
            pendingSoundEndedToastAt = nil
            if !expired {
                deliverToast(toast)
            }
        }
    }

    package func deliverSoundEndedToast(_ message: SoundEndedMessage, onForeground: (SoundEndedMessage) -> Void) {
        if isAppActive {
            onForeground(message)
        } else {
            pendingSoundEndedToast = message
            pendingSoundEndedToastAt = clock.now()
        }
    }

    package func pruneExpiredPendingToast(now: Date) {
        if let toastAt = pendingSoundEndedToastAt, now.timeIntervalSince(toastAt) >= 600 {
            pendingSoundEndedToast = nil
            pendingSoundEndedToastAt = nil
        }
    }

    package func handleSoundEndingNotice(
        state: ScreenStateResponse,
        for id: String,
        onForeground: (SoundEndedMessage) -> Void
    ) {
        guard let ended = state.ended, ended.what == .sound, lastNotifiedEndedEpoch[id] != ended.epoch else { return }
        lastNotifiedEndedEpoch[id] = ended.epoch
        let msg = ScreenDecisions.soundEndedMessage(reason: ended.reason)
        deliverSoundEndedToast(msg, onForeground: onForeground)
    }

    @discardableResult
    package func updateMenuBarSound(holdingSoundAlone: Bool, activeId: String?, pcName: String) -> MenuBarSoundFacts {
        let next = MenuBarSoundFacts(
            connectionId: holdingSoundAlone ? activeId : nil,
            pcName: holdingSoundAlone ? pcName : nil,
            isHoldingSoundAlone: holdingSoundAlone
        )
        if menuBarSound != next {
            menuBarSound = next
        }
        return menuBarSound
    }

    package func syncNowPlaying(
        holdingSoundAlone: Bool,
        activeId: String?,
        snapshots: [String: PcScreenSnapshot],
        title: String,
        onPlay: @escaping @MainActor (String) async -> Void,
        onPause: @escaping @MainActor (String) async -> Void
    ) {
        if holdingSoundAlone, let id = activeId {
            nowPlaying.update(
                state: .playing(title: title),
                onPlay: { Task { @MainActor in await onPlay(id) } },
                onPause: { Task { @MainActor in await onPause(id) } }
            )
        } else if activeId == nil, let pausedId = pausedSoundConnectionId,
                  let snap = snapshots[pausedId], let state = snap.state,
                  snap.access.screenGranted, snap.access.hostSoundSupported,
                  state.video != .selfDevice, state.audio.on == .none
        {
            nowPlaying.update(
                state: .paused(title: title),
                onPlay: { Task { @MainActor in await onPlay(pausedId) } },
                onPause: {}
            )
        } else {
            pausedSoundConnectionId = nil
            nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        }
    }

    package func buildSatelliteAudioStreamFacts(
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        v8Stream: ActiveV8StreamState?,
        telemetry: ScreenMediaTelemetry,
        hasSavedAudioOverride: Bool
    ) -> PlayAudioStreamFacts {
        let stream = activeState?.stream
        let pipeline = activeSnap?.access.hostPipeline
        let receiving = (activeState?.audio.on == .selfDevice || v8Stream != nil)
            && (stream?.audio != nil || telemetry.audioHealth.isPlaying)
        let configured = pipeline?.soundStrategyConfigured
        let lockedByHost = (stream?.audio?.soundStrategyLocked ?? false) || (configured != nil && configured != .auto)
        let activeStrategy = stream?.audio?.soundStrategy
            ?? stream?.telemetry?.soundStrategyActive
            ?? pipeline?.soundStrategyActive
        let castName: String? = if case let .cast(_, name, _) = activeState?.video, !name.isEmpty {
            name
        } else {
            nil
        }
        let outputInfo = audioOutputInfo.currentOutputDeviceInfo()
        let v8Route = v8Stream?.audioRoute ?? (activeState?.audio.route == .off ? .off : .withStream)
        let deliveredChannels = stream?.audio?.channels ?? v8Stream?.audioChannels ?? telemetry.audioHealth.channels
        let capturedChannels = stream?.audio?.capturedChannels ?? v8Stream?.capturedChannels
        return PlayAudioStreamFacts(
            receivingSound: receiving,
            locallyMuted: userLocalSoundMuted,
            channels: deliveredChannels,
            capturedChannels: capturedChannels,
            isPcm16: telemetry.audioHealth.isPcm16,
            bitrateKbps: stream?.audio?.bitrateKbps,
            activeStrategy: activeStrategy,
            strategyLockedByHost: lockedByHost,
            hostPeriodMs: pipeline?.soundPeriodMs,
            castTargetName: castName,
            outputDeviceName: outputInfo.name,
            outputDeviceMaxChannels: outputInfo.maxChannels,
            localBufferFrames: outputInfo.bufferFrames,
            supportsDualAudioRoute: activeState?.multiStream?.enabled == true,
            audioRouteV8: v8Route,
            hasSavedAudioOverride: hasSavedAudioOverride
        )
    }

    package func resolveTelemetryAudioState(
        hostSoundSupported: Bool,
        audio: ScreenAudioState?
    ) -> ScreenTelemetryAudioState {
        guard hostSoundSupported, let audio else { return .noSound }
        if audio.route == .off {
            return .soundOff
        }
        switch audio.on {
        case .selfDevice: return .soundOn
        case .other, .cast: return .soundElsewhere
        case .none: return .noSound
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Narrow storage seam isolating Screen collaborators from `ConnectionStore` / `wifi.store`.
package protocol ScreenGrantRepository: AnyObject {
    func allScreenGrants() -> [String: RememberedScreenGrant]
    func markScreenRevoked(for id: String)
    func rememberScreenApps(_ apps: [ScreenApp], for id: String)
    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride
    func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String)
    func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride
    func clipboardSyncEnabled(for connectionId: String) -> Bool
    func swapCommandControl(for connectionId: String) -> Bool
}

/// Injectable CoreAudio output device probe seam so audio coordinators test 2.0/5.1/7.1 deterministically.
package protocol AudioOutputInfoProviding: Sendable {
    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo
    func maxOutputChannels() -> Int
}

/// Injectable host/decoder hardware capabilities probe seam.
package protocol HardwareCapabilitiesProviding: Sendable {
    func supportsAv1HardwareDecode() -> Bool
}

/// Typed UI & lifecycle events emitted by `ScreenCoordinator` (replaces scattered mutable closure hooks).
package enum ScreenUiEvent: Equatable, Sendable {
    case openPlayWindow
    case closePlayWindow
    case playSessionModeChanged
    case soundEndedToast(SoundEndedMessage)
    case castTargetGone(CastTargetGoneNotice)
    case remoteClipboardReceived(connectionId: String, text: String)
    case sessionCreated(connectionId: String, streamId: UInt32)
}

/// Single constructor-injected host bridge replacing all 14 post-init mutable closures on `ScreenCoordinator`.
@MainActor
package protocol ScreenHostBridge: AnyObject {
    func handleScreenEvent(_ event: ScreenUiEvent)
    func nowPlayingTitle() -> String
    func displayMetrics() -> ScreenDisplayMetrics
    func globalStreamSettings() -> StreamQuickSettings
    func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate
    func stopMoonlightStream(hostId: String)
    func setMoonlightLocalMute(hostId: String, muted: Bool)
    func reconfigureMoonlightStream(hostId: String, settings: StreamQuickSettings) async -> Bool
    func moonlightTelemetry(hostId: String) -> (ScreenMediaTelemetry, ScreenTelemetrySnapshot)?
    func didUpdateScreenState(_ coordinator: ScreenCoordinator)
}

package extension ScreenHostBridge {
    func didUpdateScreenState(_: ScreenCoordinator) {}
}

/// Default mutable closure-backed bridge adapter used by tests and incremental migration.
@MainActor
package final class ClosureScreenHostBridge: ScreenHostBridge {
    package var onEvent: (@MainActor (ScreenUiEvent) -> Void)?
    package var nowPlayingTitleProvider: () -> String
    package var displayMetricsProvider: () -> ScreenDisplayMetrics
    package var globalStreamSettingsProvider: () -> StreamQuickSettings
    package var hostCapabilityGateProvider: (String) -> StreamHostCapabilityGate
    package var onMoonlightStopRequested: ((String) -> Void)?
    package var onMoonlightLocalMuteChanged: ((String, Bool) -> Void)?
    package var onMoonlightReconfigureRequested: ((String, StreamQuickSettings) async -> Bool)?
    package var moonlightTelemetryProvider: ((String) -> (ScreenMediaTelemetry, ScreenTelemetrySnapshot)?)?
    package var onScreenStateUpdated: (@MainActor (ScreenCoordinator) -> Void)?

    package init(
        nowPlayingTitleProvider: @escaping () -> String = { "PC sound" },
        displayMetricsProvider: @escaping () -> ScreenDisplayMetrics = { ScreenDisplayMetrics() },
        globalStreamSettingsProvider: @escaping () -> StreamQuickSettings = { StreamQuickSettings() },
        hostCapabilityGateProvider: @escaping (String) -> StreamHostCapabilityGate = { _ in .unrestricted }
    ) {
        self.nowPlayingTitleProvider = nowPlayingTitleProvider
        self.displayMetricsProvider = displayMetricsProvider
        self.globalStreamSettingsProvider = globalStreamSettingsProvider
        self.hostCapabilityGateProvider = hostCapabilityGateProvider
    }

    package func handleScreenEvent(_ event: ScreenUiEvent) {
        onEvent?(event)
    }

    package func nowPlayingTitle() -> String {
        nowPlayingTitleProvider()
    }

    package func displayMetrics() -> ScreenDisplayMetrics {
        displayMetricsProvider()
    }

    package func globalStreamSettings() -> StreamQuickSettings {
        globalStreamSettingsProvider()
    }

    package func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate {
        hostCapabilityGateProvider(connectionId)
    }

    package func stopMoonlightStream(hostId: String) {
        onMoonlightStopRequested?(hostId)
    }

    package func setMoonlightLocalMute(hostId: String, muted: Bool) {
        onMoonlightLocalMuteChanged?(hostId, muted)
    }

    package func reconfigureMoonlightStream(hostId: String, settings: StreamQuickSettings) async -> Bool {
        await onMoonlightReconfigureRequested?(hostId, settings) ?? false
    }

    package func moonlightTelemetry(hostId: String) -> (ScreenMediaTelemetry, ScreenTelemetrySnapshot)? {
        moonlightTelemetryProvider?(hostId)
    }

    package func didUpdateScreenState(_ coordinator: ScreenCoordinator) {
        onScreenStateUpdated?(coordinator)
    }
}

/// Exhaustive executor for every `[ScreenSessionEffect]` produced by `reduceScreenSession(_:_:)`.
@MainActor
package protocol ScreenEffectExecuting: AnyObject {
    func openMediaLane(offer: ScreenStreamOffer, for pcId: String) async
    func openPlaySurface(for pcId: String)
    func closePlaySurface(for pcId: String)
    func autoBindControllers(for pcId: String)
    func teardownMediaLane(for pcId: String)
    func deleteV8Stream(streamId: UInt32, stopApp: Bool, for pcId: String) async
    func patchV8StreamToSoundAlone(streamId: UInt32, for pcId: String) async
    func postLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) async
    func stopMoonlightStream(for pcId: String)
    func revokeScreenGrant(for pcId: String)
    func surfaceConflict(_ notice: MultiStreamConflictNotice, for pcId: String)
    func surfaceAdminStopped(for pcId: String)
}

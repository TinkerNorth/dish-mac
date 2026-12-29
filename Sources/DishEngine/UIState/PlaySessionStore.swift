// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// Value slice consolidating overlay & toast facts on `PlaySessionStore` so the
/// `@Observable` store stays strictly `<= 12` flat stored properties (`ERR-R4-17`).
package struct PlaySessionOverlayState: Equatable {
    package var activeJoinPrompt: MultiStreamJoinPrompt?
    package var conflictNotice: MultiStreamConflictNotice?
    package var selectedDestinations: [String: String] = [:]
    package var pointerLocked = false
    package var modeToastMode: ScreenSessionMode?
    package var liveHealth = LiveHealthSnapshot()

    package init() {}
}

/// Typed Play-surface input intents dispatched from `PlayWindowView`.
package enum PlayInputEvent: Sendable {
    case key(macKeyCode: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool)
    case virtualKey(hidUsage: UInt16, modifiers: HidModifierMask)
    case text(String)
    case specialKey(SpecialKeyChord)
    case pointerAbs(x: UInt16, y: UInt16)
    case pointerRel(dx: Int16, dy: Int16)
    case mouseButton(button: UInt8, down: Bool)
    case scroll(vertical: Int16, horizontal: Int16)
    case releaseKeys
    case clipboardText(String)
    case setPointerLocked(Bool)
    case togglePointerLock
}

/// Typed Play-surface lifecycle, sound, and destination intents.
package enum PlaySurfaceAction: Sendable {
    case playApp(connectionId: String, appId: String)
    case showHere(connectionId: String)
    case showOnCast(connectionId: String, targetId: String)
    case stop(connectionId: String, alsoStopSoundHere: Bool)
    case setSoundHere(connectionId: String)
    case setSoundWithScreen(connectionId: String)
    case setSoundOff(connectionId: String)
    case setLocalMuted(Bool)
    case setMoonlightMuted(Bool, connectionId: String)
    case closeApp(connectionId: String, appId: String, appName: String)
    case forceCloseApp(connectionId: String, appId: String, appName: String)
    case dismissStillRunning(connectionId: String)
    case toggleSessionMode
    case setSessionMode(ScreenSessionMode)
    case setWindowVisibility(visible: Bool, miniaturized: Bool)
    case setWindowOcclusion(Bool)
    case windowClosed
    case updateDisplayMetrics(ScreenDisplayMetrics)
    case setAudioPopoverOpen(Bool)
    case setTargetsPolling(connectionId: String?)
    case selectDestination(targetId: String?, connectionId: String)
    case setCastOverlay(connectionId: String, mode: ScreenCastOverlayMode)
    case cancelPendingTilePress
    case dismissDiagnostic
    case switchToH264
}

/// Typed live stream settings edits and save/reset promotions (`D-103`, `D-110`).
package enum PlayStreamSettingsAction: Sendable {
    case applyLive(StreamQuickSettings, connectionId: String)
    case resetLive(connectionId: String, appId: String?)
    case resetLiveVideo(connectionId: String, appId: String?)
    case resetLiveAudio(connectionId: String, appId: String?)
    case saveLiveVideoForPc(connectionId: String, settings: StreamQuickSettings)
    case saveLiveVideoForGame(connectionId: String, appId: String, settings: StreamQuickSettings)
    case saveLiveAudioForPc(connectionId: String, settings: StreamQuickSettings)
    case saveLiveAudioForGame(connectionId: String, appId: String, settings: StreamQuickSettings)
}

/// Typed Protocol 8 multi-stream join, roster, and routing intents (`D-106`).
package enum PlayMultiStreamAction: Sendable {
    case joinAttach(connectionId: String, displayId: String, appId: String?)
    case joinPhysical(connectionId: String, displayId: String, appId: String?)
    case joinVirtual(connectionId: String, appId: String?)
    case joinTakeOver(connectionId: String, appId: String?)
    case dismissJoinPrompt
    case dismissConflict
    case leave(connectionId: String, keepSoundAlone: Bool)
    case setAudioRouteV8(MultiStreamAudioRoute, connectionId: String)
    case refreshRoster(connectionId: String)
    case switchDisplay(connectionId: String, displayId: String)
    case setViewerInputPolicy(connectionId: String, streamId: UInt32, mode: StreamInputControlMode)
    case removeViewerStream(connectionId: String, streamId: UInt32)
    case setRosterPanicMute(connectionId: String, muted: Bool)
}

/// Thin `@Observable` UI store for the Play window, telemetry leaves, sound-alone
/// facts, and Protocol 8 multi-stream state (`11 <= 12` flat stored properties).
@MainActor
@Observable
package final class PlaySessionStore {

    package internal(set) var window = PlayWindowFacts()
    package internal(set) var telemetry = ScreenMediaTelemetry()
    package internal(set) var perStageTelemetry = ScreenTelemetrySnapshot()
    package internal(set) var telemetryHudMode: PlayTelemetryHudMode = .off
    package internal(set) var snapshots: [String: PcScreenSnapshot] = [:]
    package internal(set) var rememberedGrants: [String: RememberedScreenGrant] = [:]
    package internal(set) var sessionVisiblePlayIds: Set<String> = []
    package internal(set) var openConnectionId: String?
    package internal(set) var menuBarSound = MenuBarSoundFacts()
    package internal(set) var overlay = PlaySessionOverlayState()

    @ObservationIgnored weak var container: AppContainer?

    package init() {}

    package var telemetryHudEnabled: Bool {
        telemetryHudMode != .off
    }

    package var frameMailbox: ScreenFrameMailbox {
        container?.runtime.screen.frameMailbox ?? ScreenFrameMailbox()
    }

    package var heldViewerTagHex: String? {
        container?.runtime.screen.heldViewerTagHex
    }

    func sync(from screen: ScreenCoordinator) {
        assignIfChanged(&window, screen.playWindow)
        assignIfChanged(&telemetry, screen.playTelemetry)
        assignIfChanged(&perStageTelemetry, screen.playPerStageTelemetry)
        assignIfChanged(&snapshots, screen.snapshots)
        assignIfChanged(&rememberedGrants, screen.rememberedGrants)
        assignIfChanged(&sessionVisiblePlayIds, screen.sessionVisiblePlayIds)
        assignIfChanged(&openConnectionId, screen.playWindowOpenConnectionId)
        assignIfChanged(&menuBarSound, screen.menuBarSound)
        if overlay.activeJoinPrompt != screen.activeMultiStreamJoinPrompt {
            overlay.activeJoinPrompt = screen.activeMultiStreamJoinPrompt
        }
        if overlay.conflictNotice != screen.multiStreamConflictNotice {
            overlay.conflictNotice = screen.multiStreamConflictNotice
        }
    }
}

package extension PlaySessionStore {

    func sendInput(_ event: PlayInputEvent) {
        container?.coordinators.playInput.handleInput(event)
    }

    @discardableResult
    func togglePointerLock() -> Bool {
        container?.coordinators.playInput.togglePlayPointerLock() ?? false
    }

    func performPlay(_ action: PlaySurfaceAction) {
        container?.coordinators.playSession.performPlay(action)
    }

    func performSettings(_ action: PlayStreamSettingsAction) {
        container?.coordinators.streamSettings.performLiveSettingsAction(action)
    }

    func performMultiStream(_ action: PlayMultiStreamAction) {
        container?.coordinators.playSession.performMultiStream(action)
    }

    func toggleTelemetryHud() {
        container?.coordinators.playSession.togglePlayTelemetryHud()
    }

    func setTelemetryHudMode(_ mode: PlayTelemetryHudMode) {
        container?.coordinators.playSession.setPlayTelemetryHudMode(mode)
    }

    func playApp(connectionId: String, appId: String) {
        performPlay(.playApp(connectionId: connectionId, appId: appId))
    }

    func showScreenHere(connectionId: String) {
        performPlay(.showHere(connectionId: connectionId))
    }

    func showScreenOnCast(connectionId: String, targetId: String) {
        performPlay(.showOnCast(connectionId: connectionId, targetId: targetId))
    }

    func stopScreen(connectionId: String, alsoStopSoundHere: Bool = false) {
        performPlay(.stop(connectionId: connectionId, alsoStopSoundHere: alsoStopSoundHere))
    }

    func setSoundHere(connectionId: String) {
        performPlay(.setSoundHere(connectionId: connectionId))
    }

    func setSoundWithScreen(connectionId: String) {
        performPlay(.setSoundWithScreen(connectionId: connectionId))
    }

    func setSoundOff(connectionId: String) {
        performPlay(.setSoundOff(connectionId: connectionId))
    }

    func setSoundMutedForMoonlight(_ muted: Bool, connectionId: String) {
        performPlay(.setMoonlightMuted(muted, connectionId: connectionId))
    }

    func closeApp(connectionId: String, appId: String, appName: String) {
        performPlay(.closeApp(connectionId: connectionId, appId: appId, appName: appName))
    }

    func forceCloseApp(connectionId: String, appId: String, appName: String) {
        performPlay(.forceCloseApp(connectionId: connectionId, appId: appId, appName: appName))
    }

    func leaveStream(connectionId: String, keepSoundAlone: Bool = false) {
        performMultiStream(.leave(connectionId: connectionId, keepSoundAlone: keepSoundAlone))
    }

    func toggleSessionMode() {
        performPlay(.toggleSessionMode)
    }

    func selectDestination(_ targetId: String?, for connectionId: String) {
        performPlay(.selectDestination(targetId: targetId, connectionId: connectionId))
    }

    func setCastOverlay(connectionId: String, mode: ScreenCastOverlayMode) {
        performPlay(.setCastOverlay(connectionId: connectionId, mode: mode))
    }

    func setTargetsPolling(connectionId: String?) {
        performPlay(.setTargetsPolling(connectionId: connectionId))
    }

    func cancelPendingTilePress() {
        performPlay(.cancelPendingTilePress)
    }
}

private func assignIfChanged<T: Equatable>(_ target: inout T, _ value: T) {
    if target != value {
        target = value
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream, Chromecast overlay & Play diagnostic intents on `AppModel`.

import DishCore
import Foundation

package extension AppModel {

    // MARK: - Observable slices (V8 compliant multiline computed getters)

    var activeMultiStreamJoinPrompt: MultiStreamJoinPrompt? {
        screen.activeMultiStreamJoinPrompt
    }

    var multiStreamConflictNotice: MultiStreamConflictNotice? {
        screen.multiStreamConflictNotice
    }

    // MARK: - Protocol 8 Multi-Stream intents (D-106)

    func dismissMultiStreamJoinPrompt() {
        screen.dismissMultiStreamJoinPrompt()
    }

    func dismissMultiStreamConflict() {
        screen.dismissMultiStreamConflict()
    }

    func joinMultiStreamAttach(connectionId: String, displayId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        let hasBoundPad = slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        Task { @MainActor [weak self] in
            await self?.screen.joinMultiStreamAttach(
                connectionId: connectionId,
                displayId: displayId,
                appId: appId,
                hasBoundGamepad: hasBoundPad
            )
        }
    }

    func joinMultiStreamPhysical(connectionId: String, displayId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.screen.joinMultiStreamPhysical(connectionId: connectionId, displayId: displayId, appId: appId)
        }
    }

    func leavePlayStream(connectionId: String, keepSoundAlone: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            screen.handlePlayWindowClosed()
            return
        }
        Task { @MainActor [weak self] in
            await self?.screen.leaveStream(connectionId: connectionId, keepSoundAlone: keepSoundAlone)
        }
    }

    func setScreenAudioRouteV8(_ route: MultiStreamAudioRoute, for connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.setAudioRouteV8(connectionId: connectionId, route: route)
        }
    }

    func refreshMultiStreamRoster(connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.refreshMultiStreamRoster(connectionId: connectionId)
        }
    }

    func joinMultiStreamVirtual(connectionId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.screen.joinMultiStreamVirtual(connectionId: connectionId, appId: appId)
        }
    }

    func joinMultiStreamTakeOver(connectionId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.screen.joinMultiStreamTakeOver(connectionId: connectionId, appId: appId)
        }
    }

    func switchPlayDisplay(connectionId: String, displayId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.switchActiveDisplay(connectionId: connectionId, displayId: displayId)
        }
    }

    func setViewerInputPolicy(connectionId: String, streamId: UInt32, mode: StreamInputControlMode) {
        Task { @MainActor [weak self] in
            await self?.screen.setViewerInputPolicy(connectionId: connectionId, streamId: streamId, mode: mode)
        }
    }

    func removeViewerStream(connectionId: String, streamId: UInt32) {
        Task { @MainActor [weak self] in
            await self?.screen.removeViewerStream(connectionId: connectionId, streamId: streamId)
        }
    }

    func setRosterPanicMute(connectionId: String, muted: Bool) {
        Task { @MainActor [weak self] in
            await self?.screen.setRosterPanicMute(connectionId: connectionId, muted: muted)
        }
    }

    // MARK: - Chromecast & Play Destination intents (D-109)

    func setCastOverlay(connectionId: String, mode: ScreenCastOverlayMode) {
        Task { @MainActor [weak self] in
            await self?.screen.setCastOverlay(connectionId: connectionId, mode: mode)
        }
    }

    func setScreenTargetsPolling(_ active: Bool, for connectionId: String) {
        screen.setTargetsPolling(connectionId: active ? connectionId : nil)
    }

    /// Sets the preferred destination on a PC (`nil` = This Mac, `"cast:<id>"` = TV).
    /// When the PC is currently streaming, hands off immediately; when idle, stores
    /// the destination so the next game tile plays straight to that TV (D-109).
    func selectPlayDestination(_ targetId: String?, for connectionId: String) {
        if let targetId, !targetId.isEmpty {
            selectedPlayDestinations[connectionId] = targetId
            let state = screen.snapshots[connectionId]?.state
            let isLive = state?.video != nil && state?.video != ScreenVideoPlace.none
            if isLive {
                showScreenOnCast(connectionId: connectionId, targetId: targetId)
            }
        } else {
            selectedPlayDestinations.removeValue(forKey: connectionId)
            let state = screen.snapshots[connectionId]?.state
            if let video = state?.video, video != ScreenVideoPlace.none, video != .selfDevice {
                showScreenHere(connectionId: connectionId)
            }
        }
    }

    // MARK: - Play Diagnostic Recovery intents (M-06 / D-102)

    func dismissPlayDiagnostic() {
        screen.dismissDiagnosticHint()
    }

    func switchPlayToH264() {
        Task { @MainActor [weak self] in
            await self?.screen.switchToH264AfterDecoderFailure()
        }
    }
}

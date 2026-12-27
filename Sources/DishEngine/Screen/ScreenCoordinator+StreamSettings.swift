// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-103 3-tier stream settings resolution (`Global -> Per-PC -> Per-Game`) and
/// live mid-stream reconfiguration (Satellite Fast Path 1/2/3 + Moonlight `/resume`).
package extension ScreenCoordinator {

    /// Resolves `Global -> Per-PC -> Per-Game` stream settings for `(connectionId, appId)` (D-103).
    func resolvedStreamSettings(connectionId id: String, appId: String?) -> StreamQuickSettings {
        let global = globalStreamSettingsProvider()
        let pcOverride = wifi.store.pcStreamOverride(for: id)
        let appOverride = appId.map { wifi.store.appStreamOverride(for: id, appId: $0) } ?? StreamSettingsOverride()
        return StreamSettingsCascade.resolve(global: global, pc: pcOverride, app: appOverride)
    }

    /// Updates Game Mode vs. Desktop Mode for the active Play session (D-99).
    func setSessionMode(connectionId id: String, mode: ScreenSessionMode) async {
        sessionModeOverrides[id] = mode
        if activeMoonlightPlay?.hostId == id {
            playWindow.sessionMode = mode
            return
        }
        wifi.connections[id]?.sendSessionMode(SessionModePacket(mode: mode, reason: .userOverride))
        let delta = ScreenWriteDelta(sessionMode: mode.rawValue)
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// D-103 live mid-stream adjustments (`This session` scope): never silently overwrites
    /// saved Per-PC or Per-Game profiles. Applies Fast Path 1/2/3 on Satellite or seamless
    /// `/resume` + RTSP `ANNOUNCE` reconnect on Moonlight.
    func applyLiveQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        let previous = liveSessionQuickSettings ?? playWindow.quickSettings
        let isMoon = activeMoonlightPlay?.hostId == id
        let path = StreamQuickSettings.liveReconfigurePath(from: previous, to: settings, isMoonlight: isMoon)
        liveSessionQuickSettings = settings
        liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = settings.pacingMode
        playWindow.quickSettings = settings
        playWindow.liveReconfigureHelperNote = nil

        if settings.sessionMode != previous.sessionMode {
            if settings.sessionMode == .auto {
                sessionModeOverrides.removeValue(forKey: id)
                let fallbackMode: ScreenSessionMode = isMoon
                    ? (activeMoonlightPlay?.isDesktop == true ? .desktop : .game)
                    : (playWindow.isDesktop ? .desktop : .game)
                playWindow.sessionMode = fallbackMode
            } else {
                let targetMode: ScreenSessionMode = settings.sessionMode == .desktop ? .desktop : .game
                sessionModeOverrides[id] = targetMode
                playWindow.sessionMode = targetMode
                if !isMoon {
                    wifi.connections[id]?.sendSessionMode(SessionModePacket(mode: targetMode, reason: .userOverride))
                }
            }
        }

        if isMoon {
            await applyMoonlightLiveQuickSettings(hostId: id, settings: settings, path: path)
            return
        }

        guard activeMediaConnectionId == id else {
            updatePlayWindowAndMenuBar()
            return
        }
        await applySatelliteLiveQuickSettings(connectionId: id, settings: settings, path: path)
    }

    /// Backwards-compatible per-PC settings setter (persists Per-PC override and applies live if active).
    func applyQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        let global = globalStreamSettingsProvider()
        wifi.store.setPcStreamOverride(StreamSettingsOverride.diff(from: global, to: settings), for: id)
        if activeMediaConnectionId == id || activeMoonlightPlay?.hostId == id {
            await applyLiveQuickSettings(connectionId: id, settings: settings)
        } else {
            updatePlayWindowAndMenuBar()
        }
    }

    private func applyMoonlightLiveQuickSettings(
        hostId id: String,
        settings: StreamQuickSettings,
        path: StreamLiveReconfigurePath
    ) async {
        activeMoonlightPlay?.quickSettings = settings
        guard path == .fastPath3Reconnect else { return }
        liveReconfigureState = .switching
        playWindow.liveReconfigureState = .switching
        let applied = await onMoonlightReconfigureRequested?(id, settings) ?? false
        liveReconfigureState = .idle
        playWindow.liveReconfigureState = .idle
        if !applied {
            liveReconfigureHelperNote = "restart_required"
            playWindow.liveReconfigureHelperNote = liveReconfigureHelperNote
        }
    }

    private func applySatelliteLiveQuickSettings(
        connectionId id: String,
        settings: StreamQuickSettings,
        path: StreamLiveReconfigurePath
    ) async {
        switch path {
        case .none, .fastPath1Atomic:
            liveReconfigureState = .idle
        case .fastPath2InPlace:
            liveReconfigureState = .applying
        case .fastPath3Reconnect:
            liveReconfigureState = .switching
        }
        playWindow.liveReconfigureState = liveReconfigureState
        let metrics = displayMetricsProvider()
        let wire = settings.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        let modeWire = settings.sessionMode.rawValue
        let keepId = activeStreamId(for: id)
        let sparseDelta = ScreenWriteDelta(keep: keepId, sessionMode: modeWire, quickSettings: wire)
        let reply = await wifi.writeScreenDelta(for: id, delta: sparseDelta)
        if let reply, reply.httpStatus == 200, let state = reply.state {
            liveReconfigureState = .idle
            await applyState(state, for: id)
            return
        }
        if reply?.httpStatus == 400 {
            let fallback = ScreenWriteDelta(
                video: "self",
                keep: keepId,
                viewer: viewerDescriptor(),
                sessionMode: modeWire,
                quickSettings: wire
            )
            await sendWrite(connectionId: id, delta: fallback, openPlayWindowOnSelfVideo: false)
        }
        liveReconfigureState = .idle
        updatePlayWindowAndMenuBar()
    }

    internal func applyResolvedSessionModeOverride(_ mode: StreamSessionModePreference, for id: String) {
        switch mode {
        case .auto:
            sessionModeOverrides.removeValue(forKey: id)
        case .game:
            sessionModeOverrides[id] = .game
        case .desktop:
            sessionModeOverrides[id] = .desktop
        }
    }
}

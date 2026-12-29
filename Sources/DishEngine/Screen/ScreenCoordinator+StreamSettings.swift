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
        if activeMoonlightContext?.hostId == id {
            playWindow.sessionMode = mode
            return
        }
        wifi.connections[id]?.sendSessionMode(SessionModePacket(mode: mode, reason: .userOverride))
        let delta = ScreenWriteDelta(sessionMode: mode.rawValue)
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// D-103 live mid-stream adjustments (`This session` scope): never silently overwrites
    /// saved Per-PC or Per-Game profiles. Applies Fast Path 1/2/3 on Satellite (via v8
    /// `PATCH /api/screen/streams/:id` when active, falling back to `POST /api/screen`)
    /// or seamless `/resume` + RTSP `ANNOUNCE` reconnect on Moonlight.
    func applyLiveQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        let previous = liveSessionQuickSettings ?? playWindow.quickSettings
        let isMoon = activeMoonlightContext?.hostId == id
        let path = StreamQuickSettings.liveReconfigurePath(from: previous, to: settings, isMoonlight: isMoon)
        liveSessionQuickSettings = settings
        liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = settings.pacingMode
        playWindow.quickSettings = settings
        playWindow.liveReconfigureHelperNote = nil

        if settings.sessionMode != previous.sessionMode {
            applyLiveSessionModeChange(connectionId: id, mode: settings.sessionMode, isMoon: isMoon)
        }

        if isMoon {
            await applyMoonlightLiveQuickSettings(hostId: id, settings: settings, path: path)
            return
        }

        guard activeMediaConnectionId == id || activePlaySession == .satellite(connectionId: id) else {
            updatePlayWindowAndMenuBar()
            return
        }
        let changedChroma: ScreenChromaSubsampling? = settings.color != previous.color
            ? (settings.color == .yuv444 ? .yuv444 : .yuv420)
            : nil
        await applySatelliteLiveQuickSettings(connectionId: id, settings: settings, path: path, changedChroma: changedChroma)
    }

    private func applyLiveSessionModeChange(
        connectionId id: String,
        mode: StreamSessionModePreference,
        isMoon: Bool
    ) {
        if mode == .auto {
            sessionModeOverrides.removeValue(forKey: id)
            let isDesktop = isMoon ? (activeMoonlightContext?.isDesktop == true) : playWindow.isDesktop
            playWindow.sessionMode = isDesktop ? .desktop : .game
            return
        }
        let targetMode: ScreenSessionMode = mode == .desktop ? .desktop : .game
        sessionModeOverrides[id] = targetMode
        playWindow.sessionMode = targetMode
        if !isMoon {
            wifi.connections[id]?.sendSessionMode(SessionModePacket(mode: targetMode, reason: .userOverride))
        }
    }

    /// Backwards-compatible per-PC settings setter (persists Per-PC override and applies live if active).
    func applyQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        let global = globalStreamSettingsProvider()
        wifi.store.setPcStreamOverride(StreamSettingsOverride.diff(from: global, to: settings), for: id)
        if activeMediaConnectionId == id || activeMoonlightContext?.hostId == id {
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
        if case var .moonlight(ctx) = activePlaySession, ctx.hostId == id {
            ctx.quickSettings = settings
            activePlaySession = .moonlight(ctx)
        }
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
        path: StreamLiveReconfigurePath,
        changedChroma: ScreenChromaSubsampling?
    ) async {
        liveReconfigureState = reconfigureState(for: path)
        playWindow.liveReconfigureState = liveReconfigureState
        let metrics = displayMetricsProvider()
        let wire = settings.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        let modeWire = settings.sessionMode.rawValue
        let keepId = activeStreamId(for: id)
        if await tryPatchMultiStreamQuickSettings(
            connectionId: id,
            streamId: keepId,
            sessionMode: modeWire,
            wire: wire,
            changedChroma: changedChroma
        ) {
            return
        }
        let sparseDelta = ScreenWriteDelta(keep: keepId, sessionMode: modeWire, quickSettings: wire)
        let reply = await restGateway.writeScreenDelta(for: id, delta: sparseDelta)
        if let reply, reply.httpStatus == 200, let state = reply.state {
            liveReconfigureState = .idle
            await applyState(state, for: id)
            return
        }
        if reply?.httpStatus == 400 || activeSession == nil {
            let fallback = ScreenWriteDelta(
                video: "self",
                keep: keepId,
                viewer: viewerDescriptor(),
                sessionMode: modeWire,
                quickSettings: wire
            )
            await sendWrite(connectionId: id, delta: fallback, openPlayWindowOnSelfVideo: true)
        }
        liveReconfigureState = .idle
        updatePlayWindowAndMenuBar()
    }

    private func reconfigureState(for path: StreamLiveReconfigurePath) -> StreamLiveReconfigureState {
        switch path {
        case .none, .fastPath1Atomic: .idle
        case .fastPath2InPlace: .applying
        case .fastPath3Reconnect: .switching
        }
    }

    private func tryPatchMultiStreamQuickSettings(
        connectionId id: String,
        streamId: UInt32?,
        sessionMode: String?,
        wire: StreamQuickSettingsWire,
        changedChroma: ScreenChromaSubsampling?
    ) async -> Bool {
        guard snapshots[id]?.state?.multiStream?.enabled == true,
              let streamId,
              let patchReply = await restGateway.patchScreenStream(
                  for: id,
                  streamId: streamId,
                  request: PatchStreamRequest(sessionMode: sessionMode, quickSettings: wire)
              ),
              patchReply.ok else
        {
            return false
        }
        await applyPatchMultiStreamReply(patchReply, connectionId: id, changedChroma: changedChroma)
        liveReconfigureState = .idle
        await refresh(connectionId: id)
        updatePlayWindowAndMenuBar()
        return true
    }

    private func applyPatchMultiStreamReply(
        _ reply: MultiStreamReply,
        connectionId id: String,
        changedChroma: ScreenChromaSubsampling?
    ) async {
        updateActiveV8StreamFromPatch(reply, connectionId: id)
        if reply.fastPath == 3, let offer = reply.makeStreamOffer() {
            await openDirectMediaSession(offer: offer, for: id)
            return
        }
        guard activeMediaConnectionId == id, let session = activeSession else { return }
        let v8Stream = activeV8Streams[id]
        let route = v8Stream?.audioRoute ?? .withStream
        let audioOn = route != .pcOnly && route != .off
        let channels = reply.audioChannels ?? v8Stream?.audioChannels ?? ScreenMediaConstants.audioChannels
        if let updated = reply.stream {
            session.updateMultiStreamTracks(
                video: updated,
                requestedChroma: changedChroma,
                audioEnabled: audioOn,
                audioChannels: channels
            )
        } else if reply.audioChannels != nil {
            session.updateAudioTrack(enabled: audioOn, channels: channels)
        }
    }

    private func updateActiveV8StreamFromPatch(_ reply: MultiStreamReply, connectionId id: String) {
        guard var stream = activeV8Streams[id] else { return }
        if let updated = reply.stream {
            stream.details = updated
            stream.displayId = updated.displayId ?? stream.displayId
        }
        if let audioCh = reply.audioChannels, audioCh > 0 {
            stream.audioChannels = audioCh
        }
        if let capturedCh = reply.capturedChannels, capturedCh > 0 {
            stream.capturedChannels = capturedCh
        }
        activeV8Streams[id] = stream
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

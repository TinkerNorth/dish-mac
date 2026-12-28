// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Chromecast overlay actions on `ScreenCoordinator` (D-106, D-109).

import DishCore
import Foundation

package extension ScreenCoordinator {

    /// True when joining a v8 Satellite that already has at least one active stream
    /// should ask the user whether to watch/play together or open a virtual screen.
    func buildMultiStreamJoinPrompt(
        connectionId id: String,
        appId: String?,
        hasBoundGamepad: Bool
    ) -> MultiStreamJoinPrompt? {
        guard let snap = snapshots[id],
              let state = snap.state,
              let meta = state.multiStream,
              meta.enabled else
        {
            return nil
        }
        let capacity = state.capacity ?? MultiStreamCapacityDto(
            activeStreams: state.streams.count,
            maxStreams: meta.maxStreams,
            activeVirtualDisplays: state.displays.filter(\.isVirtual).count,
            maxVirtualDisplays: meta.maxVirtualDisplays
        )
        guard capacity.maxStreams > 1,
              capacity.activeStreams >= 1,
              !state.streams.contains(where: \.isSelf) else
        {
            return nil
        }
        let primaryDisplay = state.displays.first(where: { $0.activeStreamCount > 0 })
            ?? state.displays.first(where: \.isPrimary)
            ?? state.displays.first
        let conn = wifi.connections[id]
        let pcName = conn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? id
        let canCreateVirtual = capacity.activeVirtualDisplays < capacity.maxVirtualDisplays
        let canTakeOver = !state.roster.isEmpty
        let anotherInteractive = state.streams.contains { !$0.isSelf && $0.inputMode == .interactive }
        return MultiStreamJoinPrompt(
            connectionId: id,
            pcName: pcName,
            appId: appId,
            activeDisplayId: primaryDisplay?.id ?? "primary",
            activeDisplayName: primaryDisplay?.name ?? "",
            canCreateVirtual: canCreateVirtual,
            canTakeOver: canTakeOver,
            activeStreams: capacity.activeStreams,
            maxStreams: capacity.maxStreams,
            hasBoundGamepad: hasBoundGamepad,
            anotherScreenInteractive: anotherInteractive
        )
    }

    func presentMultiStreamJoinPrompt(_ prompt: MultiStreamJoinPrompt) {
        activeMultiStreamJoinPrompt = prompt
    }

    func dismissMultiStreamJoinPrompt() {
        activeMultiStreamJoinPrompt = nil
    }

    /// Join an active v8 stream (`Watch or play together`) via `POST /api/screen/streams`.
    func joinMultiStreamAttach(
        connectionId id: String,
        displayId: String,
        appId: String?,
        hasBoundGamepad: Bool
    ) async {
        activeMultiStreamJoinPrompt = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let request = CreateStreamRequest(
            app: appId,
            displayTarget: .attach(displayId: displayId),
            requestedInputMode: hasBoundGamepad ? .gamepadOnly : .viewOnly,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Create a dedicated virtual screen (`My own virtual screen`) via `POST /api/screen/streams`.
    func joinMultiStreamVirtual(connectionId id: String, appId: String?) async {
        activeMultiStreamJoinPrompt = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let dims = resolved.resolution.resolvedDimensions(displayWidth: metrics.width, displayHeight: metrics.height)
        let spec = CreateStreamVirtualSpec(
            width: dims.width > 0 ? dims.width : max(1280, metrics.width),
            height: dims.height > 0 ? dims.height : max(720, metrics.height),
            refreshHz: resolved.refresh == .auto ? max(60, metrics.refreshHz) : resolved.refresh.rawValue,
            hdr10: resolved.hdr == .on || (resolved.hdr == .auto && metrics.supportsHdr10),
            persistentIdentity: true
        )
        let request = CreateStreamRequest(
            app: appId,
            displayTarget: .createVirtual(spec),
            requestedInputMode: .interactive,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Admin takeover (`Take over screen`) via `POST /api/screen/streams { takeOver: true }`.
    func joinMultiStreamTakeOver(connectionId id: String, appId: String?) async {
        activeMultiStreamJoinPrompt = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let request = CreateStreamRequest(
            app: appId,
            requestedInputMode: .interactive,
            takeOver: true,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Switch the active stream's captured display (`PATCH /api/screen/streams/:id`).
    func switchActiveDisplay(connectionId id: String, displayId: String) async {
        guard let sid = activeStreamId(for: id) else { return }
        let reply = await wifi.patchScreenStream(
            for: id,
            streamId: sid,
            request: PatchStreamRequest(displayId: displayId)
        )
        if let state = reply?.state {
            await applyState(state, for: id)
        }
    }

    /// Admin update of one viewer's input policy (`POST /api/screen/streams/:id/input-policy`).
    func setViewerInputPolicy(connectionId id: String, streamId: UInt32, mode: StreamInputControlMode) async {
        let reply = await wifi.setStreamInputPolicy(for: id, streamId: streamId, mode: mode)
        if let state = reply?.state {
            await applyState(state, for: id)
        }
    }

    /// Admin removal of a sibling viewer (`DELETE /api/screen/streams/:id`).
    func removeViewerStream(connectionId id: String, streamId: UInt32) async {
        let reply = await wifi.deleteScreenStream(for: id, streamId: streamId)
        if let state = reply?.state {
            await applyState(state, for: id)
        }
    }

    /// Admin toggle pausing all guest input (`POST /api/screen/roster/panic-mute`).
    func setRosterPanicMute(connectionId id: String, muted: Bool) async {
        let reply = await wifi.setRosterPanicMute(for: id, muted: muted)
        if let state = reply?.state {
            await applyState(state, for: id)
        }
    }

    /// Controls the Chromecast receiver telemetry HUD (`POST /api/screen/overlay`, D-109).
    func setCastOverlay(connectionId id: String, mode: ScreenCastOverlayMode) async {
        let ok = await wifi.setScreenOverlay(for: id, mode: mode)
        if ok {
            var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
            snap.castOverlayMode = mode
            snapshots[id] = snap
        }
    }

    /// Immediately refreshes Cast targets once (used on `404 unknownTarget` recovery).
    func refreshTargetsNow(for id: String) async {
        guard let reply = await wifi.fetchScreenTargets(for: id), let body = reply.response else { return }
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.targets = body.targets
        snap.targetsSearching = body.searching
        snap.castBlocked = body.castBlocked
        snapshots[id] = snap
    }

    private func sendCreateStream(
        connectionId id: String,
        request: CreateStreamRequest,
        resolved: StreamQuickSettings
    ) async {
        liveSessionQuickSettings = resolved
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        multiStreamInfoBanner = nil
        frameMailbox.pacingMode = resolved.pacingMode
        guard let reply = await wifi.createScreenStream(for: id, request: request) else {
            recordLocalEnding(.connectionLost, for: id)
            return
        }
        if let state = reply.state {
            let degraded = state.streams.first(where: \.isSelf)?.degradationReason
            multiStreamInfoBanner = degraded
            await applyState(state, for: id)
            if state.video == .selfDevice, ScreenDecisions.offerMatchesViewer(state.stream, viewerTagHex: viewerTagHex) {
                activePlaySession = .satellite(connectionId: id)
                playWindow.isOpen = true
                playWindowOpenConnectionId = id
                onOpenPlayWindow?()
            }
            updatePlayWindowAndMenuBar()
            return
        }
        await handleCreateStreamError(reply, connectionId: id, appId: request.app)
    }

    private func handleCreateStreamError(_ reply: MultiStreamReply, connectionId id: String, appId: String?) async {
        if reply.httpStatus == 409,
           reply.code == ProtocolConstants.virtualDisplayLimitReachedCode,
           let fallbackId = reply.errorEnvelope?.fallbackAttachDisplayId,
           !fallbackId.isEmpty
        {
            await joinMultiStreamAttach(connectionId: id, displayId: fallbackId, appId: appId, hasBoundGamepad: false)
            return
        }
        if reply.forbidden {
            wifi.store.markScreenRevoked(for: id)
            refreshRememberedGrants()
            if let conn = wifi.connections[id] {
                syncAccess(for: id, conn: conn)
            }
            return
        }
        recordLocalEnding(reply.reachable ? .couldntShowScreen : .connectionLost, for: id)
        updatePlayWindowAndMenuBar()
    }
}

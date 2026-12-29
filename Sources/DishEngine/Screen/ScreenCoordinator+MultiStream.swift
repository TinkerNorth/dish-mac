// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Chromecast overlay actions on `ScreenCoordinator`
// (D-106, D-109, `MS-MAC-01..05`, `ERR-WIRE-06..12`).

import DishCore
import Foundation

package extension ScreenCoordinator {

    /// Synchronous snapshot check for whether launching on `id` should present the
    /// Protocol 8 multi-stream Join / Start new screen popover.
    func buildMultiStreamJoinPrompt(
        connectionId id: String,
        appId: String?,
        hasBoundGamepad: Bool,
        displaysResponse: MultiStreamDisplaysResponse? = nil
    ) -> MultiStreamJoinPrompt? {
        guard let state = snapshots[id]?.state else { return nil }
        let meta = state.multiStream
        let pcState = makeScreenPcState(connectionId: id, state: state, displaysResponse: displaysResponse)
        guard pcState.speaksProtocol8,
              pcState.hasOtherActiveStream,
              !pcState.isSelfStreaming else
        {
            return nil
        }
        let displays = displaysResponse?.displays ?? state.displays
        let primaryDisplay = displays.first { $0.activeStreamCount > 0 }
            ?? displays.first(where: \.isPrimary)
            ?? displays.first
        let conn = wifi.connections[id]
        let pcName = conn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? id
        let anotherInteractive = state.streams.contains { !$0.isSelf && $0.inputMode == .interactive }
        let callerRole = meta?.callerRole ?? .guest
        let canCreateVirtual = displaysResponse != nil
            ? pcState.canCreateVirtualDisplay
            : (meta?.canCreateVirtualDisplay ?? ((meta?.maxVirtualDisplays ?? 0) > (meta?.activeVirtualDisplays ?? 0)))
        return MultiStreamJoinPrompt(
            connectionId: id,
            pcName: pcName,
            appId: appId,
            activeDisplayId: primaryDisplay?.id ?? "primary",
            activeDisplayName: primaryDisplay?.name ?? "",
            canCreateVirtual: canCreateVirtual,
            canTakeOver: callerRole == .admin,
            activeStreams: max(1, pcState.activeViewerCount),
            maxStreams: max(1, meta?.maxStreams ?? state.capacity?.maxStreams ?? 1),
            hasBoundGamepad: hasBoundGamepad,
            anotherScreenInteractive: anotherInteractive,
            unusedPhysicalDisplays: pcState.unusedPhysicalDisplays,
            virtualUnavailableReason: pcState.resolvedVirtualUnavailableReason,
            separateScreenReason: pcState.resolvedSeparateScreenReason,
            callerRole: callerRole,
            activeViewerCount: max(1, pcState.activeViewerCount)
        )
    }

    private func makeScreenPcState(
        connectionId id: String,
        state: ScreenStateResponse,
        displaysResponse: MultiStreamDisplaysResponse?
    ) -> ScreenPcState {
        let ownership: ActiveMediaOwnership = if let stream = activeV8Streams[id] {
            .v8(
                streamId: stream.streamId,
                displayId: stream.displayId ?? stream.details?.displayId,
                audioRoute: stream.audioRoute
            )
        } else if state.video == .selfDevice {
            .legacy(
                streamId: state.stream?.id ?? 0,
                video: true,
                audio: state.audio.on == .selfDevice,
                audioRoute: state.audio.route ?? .picture
            )
        } else {
            .none
        }
        return ScreenPcState(
            speaksProtocol8: state.multiStream?.enabled == true,
            screenGranted: snapshots[id]?.access.screenGranted ?? true,
            serverSnapshot: state,
            displays: displaysResponse?.displays ?? state.displays,
            virtualDisplayDriver: displaysResponse?.virtualDisplayDriver ?? MultiStreamVirtualDisplayDriverDto(),
            maxVirtualDisplays: displaysResponse?.maxVirtualDisplays ?? state.multiStream?.maxVirtualDisplays ?? 0,
            activeVirtualDisplays: displaysResponse?.activeVirtualDisplays ?? state.multiStream?.activeVirtualDisplays ?? 0,
            ownership: ownership
        )
    }

    /// Queries `GET /api/screen/displays` so unused physical displays and virtual-driver
    /// status are fresh before presenting the Join / Start new screen popover (`MS-MAC-03`).
    func prepareMultiStreamJoinPrompt(
        connectionId id: String,
        appId: String?,
        hasBoundGamepad: Bool
    ) async -> MultiStreamJoinPrompt? {
        guard buildMultiStreamJoinPrompt(connectionId: id, appId: appId, hasBoundGamepad: hasBoundGamepad) != nil else {
            return nil
        }
        let displaysReply = await restGateway.fetchScreenDisplays(for: id)
        return buildMultiStreamJoinPrompt(
            connectionId: id,
            appId: appId,
            hasBoundGamepad: hasBoundGamepad,
            displaysResponse: displaysReply?.response
        )
    }

    func presentMultiStreamJoinPrompt(_ prompt: MultiStreamJoinPrompt) {
        multiStreamConflictNotice = nil
        activeMultiStreamJoinPrompt = prompt
    }

    func dismissMultiStreamJoinPrompt() {
        activeMultiStreamJoinPrompt = nil
    }

    func dismissMultiStreamConflict() {
        multiStreamConflictNotice = nil
        if playWindow.multiStreamConflict != nil {
            playWindow.multiStreamConflict = nil
        }
    }

    /// Join an active v8 stream (`Join stream`) via `POST /api/screen/streams`.
    /// Omits `app` on `.attach` so Satellite never clobbers the active app (`MS-MAC-04`).
    func joinMultiStreamAttach(
        connectionId id: String,
        displayId: String,
        appId: String?,
        hasBoundGamepad: Bool
    ) async {
        activeMultiStreamJoinPrompt = nil
        multiStreamConflictNotice = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let request = CreateStreamRequest(
            app: nil,
            displaySource: .attach(displayId: displayId),
            inputPolicy: hasBoundGamepad ? .gamepadOnly : .viewOnly,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Start a separate interactive screen on an unused physical display (`MS-MAC-03`).
    func joinMultiStreamPhysical(connectionId id: String, displayId: String, appId: String?) async {
        activeMultiStreamJoinPrompt = nil
        multiStreamConflictNotice = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let request = CreateStreamRequest(
            app: appId,
            displaySource: .attach(displayId: displayId),
            inputPolicy: .interactive,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Create a dedicated virtual screen (`Start new screen`) via `POST /api/screen/streams`.
    func joinMultiStreamVirtual(connectionId id: String, appId: String?) async {
        activeMultiStreamJoinPrompt = nil
        multiStreamConflictNotice = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let dims = resolved.resolution.resolvedDimensions(displayWidth: metrics.width, displayHeight: metrics.height)
        let displaySource = CreateStreamDisplaySource.createVirtual(
            width: dims.width > 0 ? dims.width : max(1280, metrics.width),
            height: dims.height > 0 ? dims.height : max(720, metrics.height),
            refreshHz: resolved.refresh == .auto ? max(60, metrics.refreshHz) : resolved.refresh.rawValue,
            hdr10: resolved.hdr == .on || (resolved.hdr == .auto && metrics.supportsHdr10)
        )
        let request = CreateStreamRequest(
            app: appId,
            displaySource: displaySource,
            inputPolicy: .interactive,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Admin takeover (`Take over screen`) via `POST /api/screen/streams { takeOver: true }`.
    func joinMultiStreamTakeOver(connectionId id: String, appId: String?) async {
        activeMultiStreamJoinPrompt = nil
        multiStreamConflictNotice = nil
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        let metrics = displayMetricsProvider()
        let request = CreateStreamRequest(
            app: appId,
            inputPolicy: .interactive,
            takeOver: true,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewerDescriptor(),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
        await sendCreateStream(connectionId: id, request: request, resolved: resolved)
    }

    /// Leaves this Mac's Protocol 8 stream without disturbing other viewers (`MS-MAC-05`, `ERR-WIRE-12`):
    /// uses `DELETE /api/screen/streams/:id?stopApp=false` (or `PATCH displaySource:none audio:device_only`
    /// when retaining PC sound alone).
    func leaveStream(connectionId id: String, keepSoundAlone: Bool = false) async {
        guard let v8Id = activeV8Streams[id]?.streamId else {
            await stopPicture(connectionId: id, alsoStopSoundHere: !keepSoundAlone)
            return
        }
        if keepSoundAlone {
            await leaveV8StreamKeepingSoundAlone(connectionId: id, streamId: v8Id)
            return
        }
        activeV8Streams.removeValue(forKey: id)
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
        }
        if case .satellite(id) = activePlaySession {
            activePlaySession = .none
        }
        if playWindow.isOpen, playWindow.connectionId == id {
            closePlayWindowUI()
        }
        _ = await restGateway.deleteScreenStream(for: id, streamId: v8Id, stopApp: false)
        await refresh(connectionId: id)
    }

    private func leaveV8StreamKeepingSoundAlone(connectionId id: String, streamId v8Id: UInt32) async {
        let reply = await restGateway.patchScreenStream(
            for: id,
            streamId: v8Id,
            request: PatchStreamRequest(
                displaySource: .none(),
                audio: CreateStreamAudioRequest(route: .deviceOnly)
            )
        )
        if var stream = activeV8Streams[id] {
            if let updated = reply?.stream {
                stream.details = updated
            }
            stream.displayId = nil
            stream.audioRoute = .deviceOnly
            activeV8Streams[id] = stream
        }
        if case .satellite(id) = activePlaySession {
            activePlaySession = .none
        }
        closePlayWindowUI()
        await refresh(connectionId: id)
    }

    /// Applies one of the four D-110 live audio routes (`with_stream`, `both`, `pc_only`, `off`).
    func setAudioRouteV8(connectionId id: String, route: MultiStreamAudioRoute) async {
        if let v8Id = activeV8Streams[id]?.streamId ?? activeStreamId(for: id),
           snapshots[id]?.state?.multiStream?.enabled == true
        {
            userLocalSoundMuted = false
            activeSession?.setLocalAudioMuted(false)
            let reply = await restGateway.patchScreenStream(
                for: id,
                streamId: v8Id,
                request: PatchStreamRequest(audio: CreateStreamAudioRequest(route: route))
            )
            if reply?.ok == true {
                applyAudioRouteV8PatchReply(reply, connectionId: id, streamId: v8Id, route: route)
                await refresh(connectionId: id)
                updatePlayWindowAndMenuBar()
                return
            }
        }
        switch route {
        case .withStream, .both:
            await setSoundWithScreen(connectionId: id)
        case .deviceOnly:
            await setSoundHere(connectionId: id)
        case .pcOnly, .off:
            await setSoundOff(connectionId: id)
        }
    }

    private func applyAudioRouteV8PatchReply(
        _ reply: MultiStreamReply?,
        connectionId id: String,
        streamId v8Id: UInt32,
        route: MultiStreamAudioRoute
    ) {
        var stream = activeV8Streams[id] ?? ActiveV8StreamState(streamId: v8Id, audioRoute: route)
        stream.audioRoute = route
        if let updated = reply?.stream {
            stream.details = updated
            stream.displayId = updated.displayId ?? stream.displayId
        }
        if let audioCh = reply?.audioChannels, audioCh > 0 {
            stream.audioChannels = audioCh
        }
        if let capturedCh = reply?.capturedChannels, capturedCh > 0 {
            stream.capturedChannels = capturedCh
        }
        activeV8Streams[id] = stream
        if activeMediaConnectionId == id, let session = activeSession {
            let audioOn = route == .withStream || route == .both || route == .deviceOnly
            let channels = reply?.audioChannels ?? stream.audioChannels ?? ScreenMediaConstants.audioChannels
            session.updateAudioTrack(enabled: audioOn, channels: channels)
        }
    }

    /// Switch the active stream's captured display (`PATCH /api/screen/streams/:id`).
    func switchActiveDisplay(connectionId id: String, displayId: String) async {
        guard let sid = activeV8Streams[id]?.streamId ?? activeStreamId(for: id) else { return }
        let reply = await restGateway.patchScreenStream(
            for: id,
            streamId: sid,
            request: PatchStreamRequest(displaySource: .attach(displayId: displayId))
        )
        if let updated = reply?.stream {
            var stream = activeV8Streams[id] ?? ActiveV8StreamState(streamId: sid)
            stream.details = updated
            stream.displayId = updated.displayId ?? displayId
            activeV8Streams[id] = stream
            updatePlayWindowAndMenuBar()
        }
        if reply?.ok == true {
            await refresh(connectionId: id)
        }
    }

    /// Fetches the canonical `GET /api/screen/streams` Admin roster (`ERR-WIRE-09`).
    func refreshMultiStreamRoster(connectionId id: String) async {
        guard let reply = await restGateway.fetchScreenStreams(for: id), let body = reply.response else { return }
        if var snap = snapshots[id], var state = snap.state {
            state.streams = body.streams
            if !body.displays.isEmpty {
                state.displays = body.displays
            }
            var meta = state.multiStream ?? MultiStreamMetaDto()
            meta.sessions = body.sessions
            meta.activeStreamCount = max(body.streams.count, body.sessions.count)
            meta.panicMuteActive = body.panicMutedGuests
            meta.callerRole = body.callerRole
            state.multiStream = meta
            snap.state = state
            snapshots[id] = snap
            updatePlayWindowAndMenuBar()
        }
    }

    /// Admin update of one viewer's input policy (`POST /api/screen/streams/:id/input-policy`).
    func setViewerInputPolicy(connectionId id: String, streamId: UInt32, mode: StreamInputControlMode) async {
        let reply = await restGateway.setStreamInputPolicy(for: id, streamId: streamId, mode: mode)
        if reply?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    /// Admin removal of a sibling viewer (`DELETE /api/screen/streams/:id?stopApp=false`).
    func removeViewerStream(connectionId id: String, streamId: UInt32) async {
        let reply = await restGateway.deleteScreenStream(for: id, streamId: streamId, stopApp: false)
        if reply?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    /// Admin toggle pausing all guest input (`POST /api/screen/roster/panic-mute`).
    func setRosterPanicMute(connectionId id: String, muted: Bool) async {
        let reply = await restGateway.setRosterPanicMute(for: id, muted: muted)
        if reply?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    /// Controls the Chromecast receiver telemetry HUD (`POST /api/screen/overlay`, D-109).
    func setCastOverlay(connectionId id: String, mode: ScreenCastOverlayMode) async {
        let ok = await restGateway.setScreenOverlay(for: id, mode: mode)
        if ok {
            var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
            snap.castOverlayMode = mode
            snapshots[id] = snap
        }
    }

    /// Immediately refreshes Cast targets once (used on `404 unknownTarget` recovery).
    func refreshTargetsNow(for id: String) async {
        guard let reply = await restGateway.fetchScreenTargets(for: id), let body = reply.response else { return }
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
        guard let reply = await restGateway.createScreenStream(for: id, request: request) else {
            recordLocalEnding(.connectionLost, for: id)
            return
        }
        if reply.ok {
            await handleCreateStreamSuccess(reply, connectionId: id, route: request.audio?.route ?? .withStream)
            return
        }
        handleCreateStreamError(reply, connectionId: id)
    }

    /// Opens the UDP media session directly from HTTP 201 (`MS-MAC-01`) without waiting
    /// on Guest `GET /api/screen` (`video: "other"`, `stream: nil`).
    private func handleCreateStreamSuccess(
        _ reply: MultiStreamReply,
        connectionId id: String,
        route: MultiStreamAudioRoute
    ) async {
        if let sid = reply.streamId {
            activeV8Streams[id] = ActiveV8StreamState(
                streamId: sid,
                displayId: reply.stream?.displayId,
                details: reply.stream,
                audioRoute: route,
                audioChannels: (reply.audioChannels ?? 0) > 0 ? reply.audioChannels : nil,
                capturedChannels: (reply.capturedChannels ?? 0) > 0 ? reply.capturedChannels : nil
            )
        }
        multiStreamInfoBanner = reply.stream?.degradationReason
        if let offer = reply.makeStreamOffer() {
            await openDirectMediaSession(offer: offer, for: id)
        }
        await refresh(connectionId: id)
        updatePlayWindowAndMenuBar()
    }

    private func handleCreateStreamError(_ reply: MultiStreamReply, connectionId id: String) {
        // ERR-WIRE-10: NEVER revoke screen grant on non-SCREEN_NOT_GRANTED 403s!
        if reply.forbidden,
           handleScreenNotGrantedIfNeeded(
               operation: .createStream,
               httpStatus: reply.httpStatus,
               code: reply.code,
               error: reply.error,
               for: id
           )
        {
            return
        }
        // MS-MAC-04: surface explicit 409/503 conflict banner — NEVER silently auto-attach!
        if reply.httpStatus == 409 || reply.httpStatus == 503 {
            multiStreamConflictNotice = MultiStreamConflictNotice(
                code: reply.code ?? ProtocolConstants.virtualDisplayLimitReachedCode,
                message: reply.error ?? "",
                fallbackAttachDisplayId: reply.errorEnvelope?.fallbackAttachDisplayId,
                maxVirtualDisplays: reply.errorEnvelope?.maxVirtualDisplays,
                installedVersion: reply.errorEnvelope?.installedVersion,
                bundledVersion: reply.errorEnvelope?.bundledVersion
            )
            updatePlayWindowAndMenuBar()
            return
        }
        recordLocalEnding(reply.reachable ? .couldntShowScreen : .connectionLost, for: id)
        updatePlayWindowAndMenuBar()
    }
}

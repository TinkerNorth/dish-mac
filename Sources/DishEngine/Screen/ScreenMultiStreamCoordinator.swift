// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns Protocol 8 multi-stream state (`activeV8Streams: [String: ActiveV8StreamState]`,
/// `pcSessionStates: [String: ScreenPcState]`, join prompt, conflict notice, and info banner)
/// and is the SOLE consumer & exhaustive effect interpreter of `reduceScreenSession(_:_:)`.
@MainActor
package final class ScreenMultiStreamCoordinator {

    package private(set) var activeV8Streams: [String: ActiveV8StreamState] = [:]
    package private(set) var pcSessionStates: [String: ScreenPcState] = [:]
    package var activeJoinPrompt: MultiStreamJoinPrompt?
    package var conflictNotice: MultiStreamConflictNotice?
    package var infoBanner: String?

    private let restGateway: any ScreenRestGateway

    package init(restGateway: any ScreenRestGateway) {
        self.restGateway = restGateway
    }

    /// Sole entry point for `ScreenSessionReducer` transitions: interprets 100% of
    /// returned `[ScreenSessionEffect]` via an exhaustive `switch` (zero discarded effects).
    package func dispatch(
        _ event: ScreenSessionEvent,
        for pcId: String,
        executor: any ScreenEffectExecuting
    ) async {
        var current = pcSessionStates[pcId] ?? makeDefaultPcState(for: pcId)
        current.speaksProtocol8 = restGateway.speaksProtocol8(for: pcId) || current.speaksProtocol8
        let (nextState, effects) = reduceScreenSession(current, event)
        if pcSessionStates[pcId] != nextState {
            pcSessionStates[pcId] = nextState
        }
        for effect in effects {
            await execute(effect, for: pcId, executor: executor)
        }
    }

    package func seedState(
        for pcId: String,
        snapshot: ScreenStateResponse?,
        screenGranted: Bool,
        displaysResponse: MultiStreamDisplaysResponse? = nil
    ) -> ScreenPcState {
        let ownership: ActiveMediaOwnership = if let stream = activeV8Streams[pcId] {
            .v8(
                streamId: stream.streamId,
                displayId: stream.displayId ?? stream.details?.displayId,
                audioRoute: stream.audioRoute
            )
        } else if let state = snapshot, state.video == .selfDevice {
            .legacy(
                streamId: state.stream?.id ?? 0,
                video: true,
                audio: state.audio.on == .selfDevice,
                audioRoute: state.audio.route ?? .picture
            )
        } else {
            .none
        }
        let next = ScreenPcState(
            speaksProtocol8: snapshot?.multiStream?.enabled == true || restGateway.speaksProtocol8(for: pcId),
            screenGranted: screenGranted,
            serverSnapshot: snapshot,
            displays: displaysResponse?.displays ?? snapshot?.displays ?? [],
            virtualDisplayDriver: displaysResponse?.virtualDisplayDriver ?? MultiStreamVirtualDisplayDriverDto(),
            maxVirtualDisplays: displaysResponse?.maxVirtualDisplays ?? snapshot?.multiStream?.maxVirtualDisplays ?? 0,
            activeVirtualDisplays: displaysResponse?.activeVirtualDisplays ?? snapshot?.multiStream?.activeVirtualDisplays ?? 0,
            ownership: ownership
        )
        pcSessionStates[pcId] = next
        return next
    }

    package func buildJoinPrompt(
        connectionId id: String,
        pcName: String,
        snapshot: PcScreenSnapshot?,
        appId: String?,
        hasBoundGamepad: Bool,
        displaysResponse: MultiStreamDisplaysResponse? = nil
    ) -> MultiStreamJoinPrompt? {
        guard let state = snapshot?.state else { return nil }
        let meta = state.multiStream
        let pcState = seedState(
            for: id,
            snapshot: state,
            screenGranted: snapshot?.access.screenGranted ?? true,
            displaysResponse: displaysResponse
        )
        guard pcState.speaksProtocol8, pcState.hasOtherActiveStream, !pcState.isSelfStreaming else { return nil }
        let displays = displaysResponse?.displays ?? state.displays
        let primaryDisplay = displays.first { $0.activeStreamCount > 0 }
            ?? displays.first(where: \.isPrimary)
            ?? displays.first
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

    package func recordCreatedStream(
        _ reply: MultiStreamReply,
        for pcId: String,
        route: MultiStreamAudioRoute
    ) {
        if let sid = reply.streamId {
            activeV8Streams[pcId] = ActiveV8StreamState(
                streamId: sid,
                displayId: reply.stream?.displayId,
                details: reply.stream,
                audioRoute: route,
                audioChannels: (reply.audioChannels ?? 0) > 0 ? reply.audioChannels : nil,
                capturedChannels: (reply.capturedChannels ?? 0) > 0 ? reply.capturedChannels : nil
            )
        }
        infoBanner = reply.stream?.degradationReason
    }

    package func updateStreamFromPatch(
        _ reply: MultiStreamReply?,
        for pcId: String,
        fallbackStreamId: UInt32? = nil,
        route: MultiStreamAudioRoute? = nil
    ) -> ActiveV8StreamState? {
        guard var stream = activeV8Streams[pcId] ?? fallbackStreamId.map({ ActiveV8StreamState(streamId: $0) }) else {
            return nil
        }
        if let route {
            stream.audioRoute = route
        }
        if let updated = reply?.stream {
            stream.details = updated
            stream.displayId = updated.displayId.isEmpty ? stream.displayId : updated.displayId
        }
        if let audioCh = reply?.audioChannels, audioCh > 0 {
            stream.audioChannels = audioCh
        }
        if let capturedCh = reply?.capturedChannels, capturedCh > 0 {
            stream.capturedChannels = capturedCh
        }
        activeV8Streams[pcId] = stream
        return stream
    }

    package func setActiveStream(_ state: ActiveV8StreamState?, for pcId: String) {
        activeV8Streams[pcId] = state
    }

    package func clearStream(for pcId: String) {
        activeV8Streams.removeValue(forKey: pcId)
    }

    package func clearStreamIfMatching(_ streamId: UInt32, for pcId: String) {
        if activeV8Streams[pcId]?.streamId == streamId {
            activeV8Streams.removeValue(forKey: pcId)
        }
    }

    @discardableResult
    package func removeStream(for pcId: String) -> ActiveV8StreamState? {
        activeV8Streams.removeValue(forKey: pcId)
    }

    package func takeAllStreamsForQuit() -> [String: ActiveV8StreamState] {
        let taken = activeV8Streams
        activeV8Streams.removeAll()
        return taken
    }

    package func updateDisplayId(_ displayId: String, details: MultiStreamEntryDto, streamId: UInt32, for pcId: String) {
        var stream = activeV8Streams[pcId] ?? ActiveV8StreamState(streamId: streamId)
        stream.details = details
        stream.displayId = details.displayId.isEmpty ? displayId : details.displayId
        activeV8Streams[pcId] = stream
    }

    package func markSoundAlone(details: MultiStreamEntryDto?, for pcId: String) {
        guard var stream = activeV8Streams[pcId] else { return }
        if let details {
            stream.details = details
        }
        stream.displayId = nil
        stream.audioRoute = .deviceOnly
        activeV8Streams[pcId] = stream
    }

    private func makeDefaultPcState(for pcId: String) -> ScreenPcState {
        ScreenPcState(speaksProtocol8: restGateway.speaksProtocol8(for: pcId), screenGranted: true)
    }

    private func execute(
        _ effect: ScreenSessionEffect,
        for pcId: String,
        executor: any ScreenEffectExecuting
    ) async {
        switch effect {
        case let .openMediaLane(offer):
            await executor.openMediaLane(offer: offer, for: pcId)
        case .openPlaySurface:
            executor.openPlaySurface(for: pcId)
        case .closePlaySurface:
            executor.closePlaySurface(for: pcId)
        case .autoBindControllers:
            executor.autoBindControllers(for: pcId)
        case .teardownMediaLane:
            activeV8Streams.removeValue(forKey: pcId)
            executor.teardownMediaLane(for: pcId)
        case let .deleteV8Stream(streamId, stopApp):
            activeV8Streams.removeValue(forKey: pcId)
            await executor.deleteV8Stream(streamId: streamId, stopApp: stopApp, for: pcId)
        case let .patchV8StreamToSoundAlone(streamId):
            markSoundAlone(details: nil, for: pcId)
            await executor.patchV8StreamToSoundAlone(streamId: streamId, for: pcId)
        case let .postLegacyStopVideo(keepSoundAlone):
            await executor.postLegacyStopVideo(keepSoundAlone: keepSoundAlone, for: pcId)
        case .stopMoonlightStream:
            executor.stopMoonlightStream(for: pcId)
        case .revokeScreenGrant:
            activeV8Streams.removeValue(forKey: pcId)
            executor.revokeScreenGrant(for: pcId)
        case let .surfaceConflict(notice):
            conflictNotice = notice
            executor.surfaceConflict(notice, for: pcId)
        case .surfaceAdminStopped:
            executor.surfaceAdminStopped(for: pcId)
        }
    }
}

package extension ScreenMultiStreamCoordinator {

    static func isScreenNotGrantedError(code: String?, error: String?) -> Bool {
        let token = (code ?? error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }
        return token.caseInsensitiveCompare(ProtocolConstants.screenNotGrantedCode) == .orderedSame
            || token == "screenNotGranted"
    }

    func makeAttachRequest(
        displayId: String,
        hasBoundGamepad: Bool,
        resolved: StreamQuickSettings,
        metrics: ScreenDisplayMetrics,
        viewer: ScreenViewerDescriptor?
    ) -> CreateStreamRequest {
        CreateStreamRequest(
            app: nil,
            displaySource: .attach(displayId: displayId),
            inputPolicy: hasBoundGamepad ? .gamepadOnly : .viewOnly,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewer,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
    }

    func makePhysicalRequest(
        displayId: String,
        appId: String?,
        resolved: StreamQuickSettings,
        metrics: ScreenDisplayMetrics,
        viewer: ScreenViewerDescriptor?
    ) -> CreateStreamRequest {
        CreateStreamRequest(
            app: appId,
            displaySource: .attach(displayId: displayId),
            inputPolicy: .interactive,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewer,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
    }

    func makeVirtualRequest(
        appId: String?,
        resolved: StreamQuickSettings,
        metrics: ScreenDisplayMetrics,
        viewer: ScreenViewerDescriptor?
    ) -> CreateStreamRequest {
        let dims = resolved.resolution.resolvedDimensions(displayWidth: metrics.width, displayHeight: metrics.height)
        let displaySource = CreateStreamDisplaySource.createVirtual(
            width: dims.width > 0 ? dims.width : max(1280, metrics.width),
            height: dims.height > 0 ? dims.height : max(720, metrics.height),
            refreshHz: resolved.refresh == .auto ? max(60, metrics.refreshHz) : resolved.refresh.rawValue,
            hdr10: resolved.hdr == .on || (resolved.hdr == .auto && metrics.supportsHdr10)
        )
        return CreateStreamRequest(
            app: appId,
            displaySource: displaySource,
            inputPolicy: .interactive,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewer,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
    }

    func makeTakeOverRequest(
        appId: String?,
        resolved: StreamQuickSettings,
        metrics: ScreenDisplayMetrics,
        viewer: ScreenViewerDescriptor?
    ) -> CreateStreamRequest {
        CreateStreamRequest(
            app: appId,
            inputPolicy: .interactive,
            takeOver: true,
            audio: CreateStreamAudioRequest(route: .withStream, soundStrategy: resolved.soundStrategy.rawValue),
            viewer: viewer,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        )
    }

    func applyRosterBody(_ body: MultiStreamStreamsResponse, to snapshot: inout PcScreenSnapshot) {
        guard var state = snapshot.state else { return }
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
        snapshot.state = state
    }

    func handleCreateReply(
        _ reply: MultiStreamReply,
        for pcId: String,
        route: MultiStreamAudioRoute,
        executor: any ScreenEffectExecuting
    ) async -> Bool {
        if reply.ok {
            recordCreatedStream(reply, for: pcId, route: route)
            if let offer = reply.makeStreamOffer() {
                await dispatch(
                    .http201StreamCreated(offer: offer, displayId: reply.stream?.displayId, audioRoute: route),
                    for: pcId,
                    executor: executor
                )
            }
            return true
        }
        let code = reply.forbidden && Self.isScreenNotGrantedError(code: reply.code, error: reply.error)
            ? ProtocolConstants.screenNotGrantedCode
            : reply.code
        let payload = ScreenHttpErrorPayload(
            operation: .createStream,
            status: reply.httpStatus,
            code: code,
            error: reply.error ?? "",
            fallbackAttachDisplayId: reply.errorEnvelope?.fallbackAttachDisplayId,
            maxVirtualDisplays: reply.errorEnvelope?.maxVirtualDisplays,
            installedVersion: reply.errorEnvelope?.installedVersion,
            bundledVersion: reply.errorEnvelope?.bundledVersion
        )
        await dispatch(.httpError(payload), for: pcId, executor: executor)
        return false
    }
}

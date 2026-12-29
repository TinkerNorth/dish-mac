// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure transition function and effects for `ScreenPcState` (`arch/03` Phase 0,
// `MS-MAC-01..05`, `ERR-WIRE-05`, `ERR-WIRE-08`, `ERR-WIRE-13`).

import Foundation

/// Structured HTTP error payload delivered to `reduceScreenSession(_:_:)`.
public struct ScreenHttpErrorPayload: Equatable, Sendable {
    public let operation: ScreenHttpOperation
    public let status: Int
    public let code: String?
    public let error: String
    public let fallbackAttachDisplayId: String?
    public let maxVirtualDisplays: Int?
    public let installedVersion: String?
    public let bundledVersion: String?

    public init(
        operation: ScreenHttpOperation,
        status: Int,
        code: String? = nil,
        error: String = "",
        fallbackAttachDisplayId: String? = nil,
        maxVirtualDisplays: Int? = nil,
        installedVersion: String? = nil,
        bundledVersion: String? = nil
    ) {
        self.operation = operation
        self.status = status
        self.code = code
        self.error = error
        self.fallbackAttachDisplayId = fallbackAttachDisplayId
        self.maxVirtualDisplays = maxVirtualDisplays
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
    }
}

/// Inputs to `reduceScreenSession(_:_:)`.
public enum ScreenSessionEvent: Equatable, Sendable {
    case http201StreamCreated(offer: ScreenStreamOffer, displayId: String?, audioRoute: MultiStreamAudioRoute)
    case httpPatchSucceeded(stream: MultiStreamEntryDto?, displayId: String?, audioRoute: MultiStreamAudioRoute?)
    case httpDeleteSucceeded(streamId: UInt32)
    case httpError(ScreenHttpErrorPayload)
    case serverStateRefreshed(ScreenStateResponse)
    case displaysRefreshed(MultiStreamDisplaysResponse)
    case leaveRequested(keepSoundAlone: Bool)
    case quitRequested
    case mediaStreamEnded(streamId: UInt32, reason: ScreenEndReason)
    case connectionDropped
    case grantChanged(granted: Bool)
}

/// Side effects emitted by `reduceScreenSession(_:_:)`.
public enum ScreenSessionEffect: Equatable, Sendable {
    case openMediaLane(ScreenStreamOffer)
    case openPlaySurface
    case closePlaySurface
    case autoBindControllers
    case teardownMediaLane
    case deleteV8Stream(streamId: UInt32, stopApp: Bool)
    case patchV8StreamToSoundAlone(streamId: UInt32)
    case postLegacyStopVideo(keepSoundAlone: Bool)
    case stopMoonlightStream
    case revokeScreenGrant
    case surfaceConflict(MultiStreamConflictNotice)
    case surfaceAdminStopped
}

/// Pure Screen session transition function enforcing v8 lifecycle invariants by construction.
public func reduceScreenSession(
    _ state: ScreenPcState,
    _ event: ScreenSessionEvent
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    switch event {
    case let .http201StreamCreated(offer, displayId, audioRoute):
        var next = state
        next.ownership = .v8(streamId: offer.id, displayId: displayId, audioRoute: audioRoute)
        next.joinConflict = nil
        return (next, [.openMediaLane(offer), .openPlaySurface, .autoBindControllers])
    case let .httpPatchSucceeded(stream, displayId, audioRoute):
        return reducePatchSucceeded(state, stream: stream, displayId: displayId, audioRoute: audioRoute)
    case let .httpDeleteSucceeded(streamId):
        return reduceDeleteSucceeded(state, streamId: streamId)
    case let .httpError(payload):
        return reduceHttpError(state, payload)
    case let .serverStateRefreshed(response):
        return reduceServerStateRefreshed(state, response: response)
    case let .displaysRefreshed(response):
        return reduceDisplaysRefreshed(state, response: response)
    case let .leaveRequested(keepSoundAlone):
        return reduceStopOwnership(state, keepSoundAlone: keepSoundAlone)
    case .quitRequested:
        return reduceStopOwnership(state, keepSoundAlone: false)
    case let .mediaStreamEnded(streamId, reason):
        return reduceMediaStreamEnded(state, streamId: streamId, reason: reason)
    case .connectionDropped:
        return reduceConnectionDropped(state)
    case let .grantChanged(granted):
        return reduceGrantChanged(state, granted: granted)
    }
}

private func reducePatchSucceeded(
    _ state: ScreenPcState,
    stream: MultiStreamEntryDto?,
    displayId: String?,
    audioRoute: MultiStreamAudioRoute?
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    if case let .v8(existingId, existingDisplay, existingRoute) = next.ownership {
        next.ownership = .v8(
            streamId: stream?.id ?? existingId,
            displayId: displayId ?? stream?.displayId ?? existingDisplay,
            audioRoute: audioRoute ?? existingRoute
        )
    }
    return (next, [])
}

private func reduceDeleteSucceeded(
    _ state: ScreenPcState,
    streamId: UInt32
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    if case let .v8(activeId, _, _) = next.ownership, activeId == streamId {
        next.ownership = .none
        return (next, [.teardownMediaLane, .closePlaySurface])
    }
    return (next, [])
}

private func reduceDisplaysRefreshed(
    _ state: ScreenPcState,
    response: MultiStreamDisplaysResponse
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.displays = response.displays
    next.virtualDisplayDriver = response.virtualDisplayDriver
    next.maxVirtualDisplays = response.maxVirtualDisplays
    next.activeVirtualDisplays = response.activeVirtualDisplays
    return (next, [])
}

private func reduceConnectionDropped(_ state: ScreenPcState) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    let hadLane = next.ownership != .none
    next.ownership = .none
    next.joinConflict = nil
    return (next, hadLane ? [.teardownMediaLane, .closePlaySurface] : [])
}

private func reduceGrantChanged(
    _ state: ScreenPcState,
    granted: Bool
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.screenGranted = granted
    if !granted, next.ownership != .none {
        next.ownership = .none
        return (next, [.teardownMediaLane, .closePlaySurface])
    }
    return (next, [])
}

private func reduceHttpError(
    _ state: ScreenPcState,
    _ payload: ScreenHttpErrorPayload
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    // MS-MAC-04 / ERR-WIRE-08: ONLY explicit SCREEN_NOT_GRANTED revokes the persisted grant.
    if payload.status == 403, payload.code == ProtocolConstants.screenNotGrantedCode {
        next.screenGranted = false
        next.ownership = .none
        return (next, [.revokeScreenGrant, .teardownMediaLane, .closePlaySurface])
    }
    if payload.status == 409 || payload.status == 503 || payload.fallbackAttachDisplayId != nil {
        let notice = MultiStreamConflictNotice(
            code: payload.code ?? "CONFLICT",
            message: payload.error,
            fallbackAttachDisplayId: payload.fallbackAttachDisplayId,
            maxVirtualDisplays: payload.maxVirtualDisplays,
            installedVersion: payload.installedVersion,
            bundledVersion: payload.bundledVersion
        )
        next.joinConflict = notice
        return (next, [.surfaceConflict(notice)])
    }
    return (next, [])
}

private func reduceServerStateRefreshed(
    _ state: ScreenPcState,
    response: ScreenStateResponse
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    next.serverSnapshot = response
    if !response.displays.isEmpty {
        next.displays = response.displays
    }
    if let meta = response.multiStream {
        next.maxVirtualDisplays = meta.maxVirtualDisplays
        next.activeVirtualDisplays = meta.activeVirtualDisplays
    }
    // MS-MAC-01: Active v8 stream is IMMUNE to legacy `video == .none/.other` or `stream == nil`
    // in Guest-scoped `GET /api/screen` snapshots — teardown occurs only on explicit end/delete/drop.
    return (next, [])
}

private func reduceStopOwnership(
    _ state: ScreenPcState,
    keepSoundAlone: Bool
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    switch state.ownership {
    case .none:
        return (next, [])
    case let .v8(streamId, _, _):
        if keepSoundAlone {
            next.ownership = .v8(streamId: streamId, displayId: nil, audioRoute: .deviceOnly)
            return (next, [.patchV8StreamToSoundAlone(streamId: streamId), .closePlaySurface])
        }
        next.ownership = .none
        return (next, [.deleteV8Stream(streamId: streamId, stopApp: false), .teardownMediaLane, .closePlaySurface])
    case .legacy:
        next.ownership = .none
        return (next, [.postLegacyStopVideo(keepSoundAlone: keepSoundAlone), .teardownMediaLane, .closePlaySurface])
    case .moonlight:
        next.ownership = .none
        return (next, [.stopMoonlightStream, .closePlaySurface])
    }
}

private func reduceMediaStreamEnded(
    _ state: ScreenPcState,
    streamId: UInt32,
    reason: ScreenEndReason
) -> (state: ScreenPcState, effects: [ScreenSessionEffect]) {
    var next = state
    let matches: Bool = switch state.ownership {
    case let .v8(activeId, _, _): activeId == streamId
    case let .legacy(activeId, _, _, _): activeId == streamId
    case .none, .moonlight: false
    }
    guard matches else { return (next, []) }
    next.ownership = .none
    var effects: [ScreenSessionEffect] = [.teardownMediaLane, .closePlaySurface]
    if reason == .adminStopped {
        effects.append(.surfaceAdminStopped)
    }
    return (next, effects)
}

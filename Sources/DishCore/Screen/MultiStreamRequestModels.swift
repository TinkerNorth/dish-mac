// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Cast REST request DTOs and structured error envelope.

import Foundation

public struct CreateStreamVirtualSpec: Encodable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshHz: Int
    public var hdr10: Bool
    public var persistentIdentity: Bool

    public init(
        width: Int,
        height: Int,
        refreshHz: Int,
        hdr10: Bool = false,
        persistentIdentity: Bool = true
    ) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.persistentIdentity = persistentIdentity
    }
}

public struct CreateStreamDisplayTarget: Encodable, Equatable, Sendable {
    public var mode: String
    public var displayId: String?
    public var virtualSpec: CreateStreamVirtualSpec?

    public init(mode: String, displayId: String? = nil, virtualSpec: CreateStreamVirtualSpec? = nil) {
        self.mode = mode
        self.displayId = displayId
        self.virtualSpec = virtualSpec
    }

    public static func attach(displayId: String) -> CreateStreamDisplayTarget {
        CreateStreamDisplayTarget(mode: "attach", displayId: displayId)
    }

    public static func createVirtual(_ spec: CreateStreamVirtualSpec) -> CreateStreamDisplayTarget {
        CreateStreamDisplayTarget(mode: "create_virtual", virtualSpec: spec)
    }
}

public struct CreateStreamAudioRequest: Encodable, Equatable, Sendable {
    public var route: MultiStreamAudioRoute
    public var source: MultiStreamAudioSource?
    public var soundStrategy: String?

    public init(
        route: MultiStreamAudioRoute = .withStream,
        source: MultiStreamAudioSource? = nil,
        soundStrategy: String? = nil
    ) {
        self.route = route
        self.source = source
        self.soundStrategy = soundStrategy
    }
}

/// Request body for `POST /api/screen/streams`.
public struct CreateStreamRequest: Encodable, Equatable, Sendable {
    public var app: String?
    public var displayTarget: CreateStreamDisplayTarget?
    public var requestedInputMode: StreamInputControlMode?
    public var takeOver: Bool?
    public var replaceStreamId: UInt32?
    public var target: String?
    public var audio: CreateStreamAudioRequest?
    public var viewer: ScreenViewerDescriptor?
    public var quickSettings: StreamQuickSettingsWire?

    public init(
        app: String? = nil,
        displayTarget: CreateStreamDisplayTarget? = nil,
        requestedInputMode: StreamInputControlMode? = nil,
        takeOver: Bool? = nil,
        replaceStreamId: UInt32? = nil,
        target: String? = nil,
        audio: CreateStreamAudioRequest? = nil,
        viewer: ScreenViewerDescriptor? = nil,
        quickSettings: StreamQuickSettingsWire? = nil
    ) {
        self.app = app
        self.displayTarget = displayTarget
        self.requestedInputMode = requestedInputMode
        self.takeOver = takeOver
        self.replaceStreamId = replaceStreamId
        self.target = target
        self.audio = audio
        self.viewer = viewer
        self.quickSettings = quickSettings
    }
}

/// Request body for `PATCH /api/screen/streams/:id`.
public struct PatchStreamRequest: Encodable, Equatable, Sendable {
    public var displayId: String?
    public var audio: CreateStreamAudioRequest?
    public var quickSettings: StreamQuickSettingsWire?
    public var sessionMode: String?

    public init(
        displayId: String? = nil,
        audio: CreateStreamAudioRequest? = nil,
        quickSettings: StreamQuickSettingsWire? = nil,
        sessionMode: String? = nil
    ) {
        self.displayId = displayId
        self.audio = audio
        self.quickSettings = quickSettings
        self.sessionMode = sessionMode
    }
}

/// Request body for `POST /api/screen/streams/:id/input-policy`.
public struct StreamInputPolicyRequest: Encodable, Equatable, Sendable {
    public var inputMode: StreamInputControlMode

    public init(inputMode: StreamInputControlMode) {
        self.inputMode = inputMode
    }
}

/// Request body for `POST /api/screen/roster/panic-mute`.
public struct RosterPanicMuteRequest: Encodable, Equatable, Sendable {
    public var muted: Bool

    public init(muted: Bool) {
        self.muted = muted
    }
}

/// Request body for `POST /api/screen/overlay`.
public struct ScreenOverlayRequest: Encodable, Equatable, Sendable {
    public var overlay: ScreenCastOverlayMode

    public init(overlay: ScreenCastOverlayMode) {
        self.overlay = overlay
    }
}

/// Structured error envelope returned by Protocol 8 endpoints (`409` carries fallback display hint).
public struct MultiStreamErrorEnvelope: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var error: String
    public var code: String?
    public var maxVirtualDisplays: Int?
    public var fallbackAttachDisplayId: String?
    public var retryAfterSec: Int?

    public init(
        ok: Bool = false,
        error: String = "",
        code: String? = nil,
        maxVirtualDisplays: Int? = nil,
        fallbackAttachDisplayId: String? = nil,
        retryAfterSec: Int? = nil
    ) {
        self.ok = ok
        self.error = error
        self.code = code
        self.maxVirtualDisplays = maxVirtualDisplays
        self.fallbackAttachDisplayId = fallbackAttachDisplayId
        self.retryAfterSec = retryAfterSec
    }

    private enum CodingKeys: String, CodingKey {
        case ok, error, code, maxVirtualDisplays, fallbackAttachDisplayId, retryAfterSec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        error = try container.decodeIfPresent(String.self, forKey: .error) ?? ""
        code = try container.decodeIfPresent(String.self, forKey: .code)
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays)
        fallbackAttachDisplayId = try container.decodeIfPresent(String.self, forKey: .fallbackAttachDisplayId)
        retryAfterSec = try container.decodeIfPresent(Int.self, forKey: .retryAfterSec)
    }
}

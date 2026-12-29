// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Cast REST response DTOs aligned 1:1 with live
// `satellite/src/net/screen_json.cpp` (`multiStreamSummaryJson`,
// `streamEntryJson`, `registryDisplayJson`, `displaysResponseJson`,
// `vdisplayDriverJson`).

import Foundation

/// Protocol 8 input policy wire enum (`Interactive` / `Gamepad only` / `View only`).
public enum StreamInputControlMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case interactive
    case gamepadOnly = "gamepad_only"
    case viewOnly = "view_only"

    public var nextCycle: StreamInputControlMode {
        switch self {
        case .viewOnly: .gamepadOnly
        case .gamepadOnly: .interactive
        case .interactive: .viewOnly
        }
    }
}

/// Protocol 8 stream audio routing wire enum (distinct from legacy `POST /api/screen`).
public enum MultiStreamAudioRoute: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case withStream = "with_stream"
    case deviceOnly = "device_only"
    case pcOnly = "pc_only"
    case both
    case off

    /// Maps legacy `ScreenAudioRoute` (`"picture"` / `"device"` / `"none"`) to v8 wire form.
    public static func fromLegacy(_ route: ScreenAudioRoute) -> MultiStreamAudioRoute {
        switch route {
        case .picture: .withStream
        case .device: .deviceOnly
        case .off: .off
        }
    }
}

/// Protocol 8 stream audio source wire enum.
public enum MultiStreamAudioSource: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case systemDefault = "system_default"
    case appProcess = "app_process"
    case excludeVoice = "exclude_voice"
}

/// Protocol 8 nested `"multiStream"` summary object inside `GET /api/screen`.
public struct MultiStreamMetaDto: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var callerRole: MultiStreamCallerRole
    public var maxStreams: Int
    public var maxCastLanes: Int
    public var maxVirtualDisplays: Int
    public var activeVirtualDisplays: Int
    public var activeStreamCount: Int
    public var activeViewerCount: Int
    public var activeVideoStreams: Int
    public var otherActiveVideoStreams: Int
    public var canJoinActiveStream: Bool?
    public var canStartSeparateScreen: Bool?
    public var canCreateVirtualDisplay: Bool?
    public var hasUnusedPhysicalDisplay: Bool?
    public var separateScreenReason: String?
    public var virtualDisplayUnavailableReason: String?
    public var panicMuteActive: Bool
    public var streams: [MultiStreamEntryDto]
    public var sessions: [MultiStreamSessionSummaryDto]
    public var displays: [MultiStreamDisplayDto]

    public init(
        enabled: Bool = false,
        callerRole: MultiStreamCallerRole = .guest,
        maxStreams: Int = 1,
        maxCastLanes: Int = 1,
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0,
        activeStreamCount: Int = 0,
        activeViewerCount: Int = 0,
        activeVideoStreams: Int = 0,
        otherActiveVideoStreams: Int = 0,
        canJoinActiveStream: Bool? = nil,
        canStartSeparateScreen: Bool? = nil,
        canCreateVirtualDisplay: Bool? = nil,
        hasUnusedPhysicalDisplay: Bool? = nil,
        separateScreenReason: String? = nil,
        virtualDisplayUnavailableReason: String? = nil,
        panicMuteActive: Bool = false,
        streams: [MultiStreamEntryDto] = [],
        sessions: [MultiStreamSessionSummaryDto] = [],
        displays: [MultiStreamDisplayDto] = []
    ) {
        (self.enabled, self.callerRole) = (enabled, callerRole)
        (self.maxStreams, self.maxCastLanes) = (maxStreams, maxCastLanes)
        (self.maxVirtualDisplays, self.activeVirtualDisplays) = (maxVirtualDisplays, activeVirtualDisplays)
        (self.activeStreamCount, self.activeViewerCount) = (activeStreamCount, activeViewerCount)
        (self.activeVideoStreams, self.otherActiveVideoStreams) = (activeVideoStreams, otherActiveVideoStreams)
        (self.canJoinActiveStream, self.canStartSeparateScreen) = (canJoinActiveStream, canStartSeparateScreen)
        (self.canCreateVirtualDisplay, self.hasUnusedPhysicalDisplay) = (canCreateVirtualDisplay, hasUnusedPhysicalDisplay)
        (self.separateScreenReason, self.virtualDisplayUnavailableReason) = (separateScreenReason, virtualDisplayUnavailableReason)
        (self.panicMuteActive, self.streams, self.sessions, self.displays) = (panicMuteActive, streams, sessions, displays)
    }

    private enum CodingKeys: String, CodingKey {
        case supported, enabled, callerRole, maxStreams, maxCastLanes, maxVirtualDisplays, activeVirtualDisplays
        case activeStreamCount, activeViewerCount, activeVideoStreams, otherActiveVideoStreams
        case canJoinActiveStream, canStartSeparateScreen, canCreateVirtualDisplay, hasUnusedPhysicalDisplay
        case separateScreenReason, virtualDisplayUnavailableReason
        case panicMutedGuests, panicMuteActive, streams, sessions, displays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maxStreams = try container.decodeIfPresent(Int.self, forKey: .maxStreams) ?? 1
        maxCastLanes = try container.decodeIfPresent(Int.self, forKey: .maxCastLanes) ?? 1
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        let supportedVal = try container.decodeIfPresent(Bool.self, forKey: .supported)
        let explicitEnabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        enabled = supportedVal ?? explicitEnabled ?? (maxStreams > 1)
        let rawRole = try container.decodeIfPresent(String.self, forKey: .callerRole)
        callerRole = MultiStreamCallerRole(wireName: rawRole)
        activeStreamCount = try container.decodeIfPresent(Int.self, forKey: .activeStreamCount) ?? 0
        activeViewerCount = try container.decodeIfPresent(Int.self, forKey: .activeViewerCount) ?? 0
        activeVideoStreams = try container.decodeIfPresent(Int.self, forKey: .activeVideoStreams) ?? 0
        otherActiveVideoStreams = try container.decodeIfPresent(Int.self, forKey: .otherActiveVideoStreams) ?? 0
        canJoinActiveStream = try container.decodeIfPresent(Bool.self, forKey: .canJoinActiveStream)
        canStartSeparateScreen = try container.decodeIfPresent(Bool.self, forKey: .canStartSeparateScreen)
        canCreateVirtualDisplay = try container.decodeIfPresent(Bool.self, forKey: .canCreateVirtualDisplay)
        hasUnusedPhysicalDisplay = try container.decodeIfPresent(Bool.self, forKey: .hasUnusedPhysicalDisplay)
        separateScreenReason = try container.decodeIfPresent(String.self, forKey: .separateScreenReason)
        virtualDisplayUnavailableReason = try container.decodeIfPresent(String.self, forKey: .virtualDisplayUnavailableReason)
        let mutedGuests = try container.decodeIfPresent(Bool.self, forKey: .panicMutedGuests)
        let legacyMuted = try container.decodeIfPresent(Bool.self, forKey: .panicMuteActive)
        panicMuteActive = mutedGuests ?? legacyMuted ?? false
        streams = (try? container.decodeIfPresent([MultiStreamEntryDto].self, forKey: .streams)) ?? []
        sessions = (try? container.decodeIfPresent([MultiStreamSessionSummaryDto].self, forKey: .sessions)) ?? []
        displays = (try? container.decodeIfPresent([MultiStreamDisplayDto].self, forKey: .displays)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .supported)
        try container.encode(callerRole.rawValue, forKey: .callerRole)
        try container.encode(maxStreams, forKey: .maxStreams)
        try container.encode(maxCastLanes, forKey: .maxCastLanes)
        try container.encode(maxVirtualDisplays, forKey: .maxVirtualDisplays)
        try container.encode(activeVirtualDisplays, forKey: .activeVirtualDisplays)
        try container.encode(panicMuteActive, forKey: .panicMutedGuests)
        try container.encode(streams, forKey: .streams)
        try container.encode(sessions, forKey: .sessions)
        try container.encode(displays, forKey: .displays)
    }
}

/// Protocol 8 derived capacity counters.
public struct MultiStreamCapacityDto: Codable, Equatable, Hashable, Sendable {
    public var activeStreams: Int
    public var maxStreams: Int
    public var activeVirtualDisplays: Int
    public var maxVirtualDisplays: Int
    public var encoderSlotsUsed: Int
    public var encoderSlotsMax: Int

    public init(
        activeStreams: Int = 0,
        maxStreams: Int = 1,
        activeVirtualDisplays: Int = 0,
        maxVirtualDisplays: Int = 0,
        encoderSlotsUsed: Int = 0,
        encoderSlotsMax: Int = 1
    ) {
        self.activeStreams = activeStreams
        self.maxStreams = maxStreams
        self.activeVirtualDisplays = activeVirtualDisplays
        self.maxVirtualDisplays = maxVirtualDisplays
        self.encoderSlotsUsed = encoderSlotsUsed
        self.encoderSlotsMax = encoderSlotsMax
    }
}

/// Physical or virtual display entry returned by `registryDisplayJson` in
/// `GET /api/screen` (`multiStream.displays[]`) and `GET /api/screen/displays`.
public struct MultiStreamDisplayDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isVirtual: Bool
    public var isPrimary: Bool
    public var width: Int
    public var height: Int
    public var refreshHz: Int
    public var hdr10: Bool
    public var activeStreamCount: Int

    public init(
        id: String,
        name: String,
        isVirtual: Bool = false,
        isPrimary: Bool = false,
        width: Int = 0,
        height: Int = 0,
        refreshHz: Int = 60,
        hdr10: Bool = false,
        activeStreamCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.isVirtual = isVirtual
        self.isPrimary = isPrimary
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.activeStreamCount = activeStreamCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, friendlyName, name, isVirtual, primary, isPrimary
        case width, height, refreshHz, hdr10, attachCount, activeStreamCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let friendly = try container.decodeIfPresent(String.self, forKey: .friendlyName) ?? ""
        let label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        let fallbackName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        name = !friendly.isEmpty ? friendly : (!label.isEmpty ? label : fallbackName)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind)
        let explicitVirtual = try container.decodeIfPresent(Bool.self, forKey: .isVirtual)
        isVirtual = kind.map { $0 == "virtual" } ?? explicitVirtual ?? false
        let primaryVal = try container.decodeIfPresent(Bool.self, forKey: .primary)
        let legacyPrimary = try container.decodeIfPresent(Bool.self, forKey: .isPrimary)
        isPrimary = primaryVal ?? legacyPrimary ?? false
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 60
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        let attaches = try container.decodeIfPresent(Int.self, forKey: .attachCount)
        let legacyActive = try container.decodeIfPresent(Int.self, forKey: .activeStreamCount)
        activeStreamCount = attaches ?? legacyActive ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(isVirtual ? "virtual" : "physical", forKey: .kind)
        try container.encode(name, forKey: .label)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(refreshHz, forKey: .refreshHz)
        try container.encode(hdr10, forKey: .hdr10)
        try container.encode(isPrimary, forKey: .primary)
        try container.encode(activeStreamCount, forKey: .attachCount)
    }
}

/// Truthful cross-OS virtual display driver status (`vdisplayDriverJson`, `ERR-WIRE-10`).
public struct MultiStreamVirtualDisplayDriverDto: Codable, Equatable, Hashable, Sendable {
    public var driverId: String
    public var available: Bool
    public var version: String?
    public var bundledVersion: String?
    public var versionState: String?
    public var inDriverEncode: Bool
    public var maxRefreshHz: Int
    public var maxDisplays: Int

    public init(
        driverId: String = "none",
        available: Bool = false,
        version: String? = nil,
        bundledVersion: String? = nil,
        versionState: String? = nil,
        inDriverEncode: Bool = false,
        maxRefreshHz: Int = 0,
        maxDisplays: Int = 0
    ) {
        self.driverId = driverId
        self.available = available
        self.version = version
        self.bundledVersion = bundledVersion
        self.versionState = versionState
        self.inDriverEncode = inDriverEncode
        self.maxRefreshHz = maxRefreshHz
        self.maxDisplays = maxDisplays
    }

    private enum CodingKeys: String, CodingKey {
        case id, driverId, installed, available, version, bundledVersion, versionState, inDriverEncode, maxRefreshHz, maxDisplays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let wireId = try container.decodeIfPresent(String.self, forKey: .id)
        let legacyId = try container.decodeIfPresent(String.self, forKey: .driverId)
        driverId = wireId ?? legacyId ?? "none"
        let installed = try container.decodeIfPresent(Bool.self, forKey: .installed)
        let legacyAvail = try container.decodeIfPresent(Bool.self, forKey: .available)
        available = installed ?? legacyAvail ?? false
        version = try container.decodeIfPresent(String.self, forKey: .version)
        bundledVersion = try container.decodeIfPresent(String.self, forKey: .bundledVersion)
        versionState = try container.decodeIfPresent(String.self, forKey: .versionState)
        inDriverEncode = try container.decodeIfPresent(Bool.self, forKey: .inDriverEncode) ?? false
        maxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .maxRefreshHz) ?? 0
        maxDisplays = try container.decodeIfPresent(Int.self, forKey: .maxDisplays) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(driverId, forKey: .id)
        try container.encode(available, forKey: .installed)
        try container.encodeIfPresent(version, forKey: .version)
        try container.encodeIfPresent(bundledVersion, forKey: .bundledVersion)
        try container.encodeIfPresent(versionState, forKey: .versionState)
        try container.encode(inDriverEncode, forKey: .inDriverEncode)
        try container.encode(maxRefreshHz, forKey: .maxRefreshHz)
        try container.encode(maxDisplays, forKey: .maxDisplays)
    }
}

/// Response from `GET /api/screen/displays` (`displaysResponseJson`).
public struct MultiStreamDisplaysResponse: Decodable, Equatable, Sendable {
    public var epoch: UInt32
    public var maxVirtualDisplays: Int
    public var activeVirtualDisplays: Int
    public var separateScreenReason: String?
    public var virtualDisplayUnavailableReason: String?
    public var displays: [MultiStreamDisplayDto]
    public var virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto

    public init(
        epoch: UInt32 = 0,
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0,
        separateScreenReason: String? = nil,
        virtualDisplayUnavailableReason: String? = nil,
        displays: [MultiStreamDisplayDto] = [],
        virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto = MultiStreamVirtualDisplayDriverDto()
    ) {
        self.epoch = epoch
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
        self.separateScreenReason = separateScreenReason
        self.virtualDisplayUnavailableReason = virtualDisplayUnavailableReason
        self.displays = displays
        self.virtualDisplayDriver = virtualDisplayDriver
    }

    private enum CodingKeys: String, CodingKey {
        case epoch, maxVirtualDisplays, activeVirtualDisplays
        case separateScreenReason, virtualDisplayUnavailableReason
        case displays, virtualDisplayDriver
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        separateScreenReason = try container.decodeIfPresent(String.self, forKey: .separateScreenReason)
        virtualDisplayUnavailableReason = try container.decodeIfPresent(String.self, forKey: .virtualDisplayUnavailableReason)
        displays = (try? container.decodeIfPresent([MultiStreamDisplayDto].self, forKey: .displays)) ?? []
        virtualDisplayDriver = (try? container.decodeIfPresent(
            MultiStreamVirtualDisplayDriverDto.self,
            forKey: .virtualDisplayDriver
        )) ?? MultiStreamVirtualDisplayDriverDto()
    }
}

/// Nested video summary inside `streamEntryJson`.
private struct MultiStreamEntryVideoDto: Decodable {
    let codec: String?
    let width: Int?
    let height: Int?
    let fps: Int?
}

/// Active stream summary inside `multiStream.streams[]` (`streamEntryJson`).
public struct MultiStreamEntryDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UInt32
    public var displayId: String
    public var displayName: String
    public var isVirtualDisplay: Bool
    public var isSelf: Bool
    public var isAdmin: Bool
    public var deviceId: String
    public var deviceName: String
    public var clientPlatform: String?
    public var inputMode: StreamInputControlMode
    public var playerSlot: Int?
    public var width: Int
    public var height: Int
    public var fps: Int
    public var codec: String?
    public var degradationReason: String?

    public init(
        id: UInt32,
        displayId: String = "",
        displayName: String = "",
        isVirtualDisplay: Bool = false,
        isSelf: Bool = false,
        isAdmin: Bool = false,
        deviceId: String = "",
        deviceName: String = "",
        clientPlatform: String? = nil,
        inputMode: StreamInputControlMode = .interactive,
        playerSlot: Int? = nil,
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        codec: String? = nil,
        degradationReason: String? = nil
    ) {
        self.id = id
        self.displayId = displayId
        self.displayName = displayName
        self.isVirtualDisplay = isVirtualDisplay
        self.isSelf = isSelf
        self.isAdmin = isAdmin
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.clientPlatform = clientPlatform
        self.inputMode = inputMode
        self.playerSlot = playerSlot
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.degradationReason = degradationReason
    }

    private enum CodingKeys: String, CodingKey {
        case streamId, id, displaySourceId, displayId, displayName, displayKind, isVirtualDisplay
        case isSelf, ownerRole, isAdmin, deviceId, deviceName, clientPlatform
        case inputPolicy, inputMode, playerSlot, video, width, height, fps, codec, degradationReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let wireId = try container.decodeIfPresent(UInt32.self, forKey: .streamId)
        id = try wireId ?? container.decodeIfPresent(UInt32.self, forKey: .id) ?? 0
        let wireDisplay = try container.decodeIfPresent(String.self, forKey: .displaySourceId)
        displayId = try wireDisplay ?? container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        let kind = try container.decodeIfPresent(String.self, forKey: .displayKind)
        let explicitVirtual = try container.decodeIfPresent(Bool.self, forKey: .isVirtualDisplay)
        isVirtualDisplay = kind.map { $0 == "virtual" } ?? explicitVirtual ?? false
        isSelf = try container.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        let ownerRole = try container.decodeIfPresent(String.self, forKey: .ownerRole)
        let explicitAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin)
        isAdmin = ownerRole.map { $0 == "admin" } ?? explicitAdmin ?? false
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        clientPlatform = try container.decodeIfPresent(String.self, forKey: .clientPlatform)
        let rawPolicy = try container.decodeIfPresent(String.self, forKey: .inputPolicy)
        let rawMode = try rawPolicy ?? container.decodeIfPresent(String.self, forKey: .inputMode)
        inputMode = rawMode.flatMap(StreamInputControlMode.init(rawValue:)) ?? .viewOnly
        playerSlot = try container.decodeIfPresent(Int.self, forKey: .playerSlot)
        let nestedVideo = try? container.decodeIfPresent(MultiStreamEntryVideoDto.self, forKey: .video)
        width = try nestedVideo?.width ?? container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try nestedVideo?.height ?? container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        fps = try nestedVideo?.fps ?? container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        codec = try nestedVideo?.codec ?? container.decodeIfPresent(String.self, forKey: .codec)
        degradationReason = try container.decodeIfPresent(String.self, forKey: .degradationReason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .streamId)
        try container.encode(displayId, forKey: .displaySourceId)
        try container.encode(isVirtualDisplay ? "virtual" : "physical", forKey: .displayKind)
        try container.encode(isAdmin ? "admin" : "guest", forKey: .ownerRole)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(deviceName, forKey: .deviceName)
        try container.encode(inputMode.rawValue, forKey: .inputPolicy)
        try container.encodeIfPresent(degradationReason, forKey: .degradationReason)
    }
}

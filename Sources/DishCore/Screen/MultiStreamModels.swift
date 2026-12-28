// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Cast REST DTOs (`POST /api/screen/streams`,
// `PATCH /api/screen/streams/:id`, `DELETE /api/screen/streams/:id`,
// `GET /api/screen/displays`, `POST /api/screen/streams/:id/input-policy`,
// `POST /api/screen/roster/panic-mute`, `POST /api/screen/overlay`).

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

/// Protocol 8 stream audio routing wire enum (distinct from legacy `POST /api/screen` `"picture"/"self"/"none"`).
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

/// Protocol 8 multi-stream capability metadata inside `GET /api/screen`.
public struct MultiStreamMetaDto: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var maxStreams: Int
    public var maxVirtualDisplays: Int
    public var panicMuteActive: Bool

    public init(
        enabled: Bool = false,
        maxStreams: Int = 1,
        maxVirtualDisplays: Int = 0,
        panicMuteActive: Bool = false
    ) {
        self.enabled = enabled
        self.maxStreams = maxStreams
        self.maxVirtualDisplays = maxVirtualDisplays
        self.panicMuteActive = panicMuteActive
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, maxStreams, maxVirtualDisplays, panicMuteActive
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        maxStreams = try container.decodeIfPresent(Int.self, forKey: .maxStreams) ?? 1
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        panicMuteActive = try container.decodeIfPresent(Bool.self, forKey: .panicMuteActive) ?? false
    }
}

/// Protocol 8 live capacity counters inside `GET /api/screen`.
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

    private enum CodingKeys: String, CodingKey {
        case activeStreams, maxStreams, activeVirtualDisplays, maxVirtualDisplays, encoderSlotsUsed, encoderSlotsMax
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activeStreams = try container.decodeIfPresent(Int.self, forKey: .activeStreams) ?? 0
        maxStreams = try container.decodeIfPresent(Int.self, forKey: .maxStreams) ?? 1
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        encoderSlotsUsed = try container.decodeIfPresent(Int.self, forKey: .encoderSlotsUsed) ?? 0
        encoderSlotsMax = try container.decodeIfPresent(Int.self, forKey: .encoderSlotsMax) ?? 1
    }
}

/// Physical or virtual display entry returned by `GET /api/screen` and `GET /api/screen/displays`.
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
        case id, name, isVirtual, isPrimary, width, height, refreshHz, hdr10, activeStreamCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        isVirtual = try container.decodeIfPresent(Bool.self, forKey: .isVirtual) ?? false
        isPrimary = try container.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 60
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        activeStreamCount = try container.decodeIfPresent(Int.self, forKey: .activeStreamCount) ?? 0
    }
}

/// Truthful cross-OS virtual display driver status (`GET /api/screen/displays`).
public struct MultiStreamVirtualDisplayDriverDto: Codable, Equatable, Hashable, Sendable {
    public var driverId: String
    public var available: Bool
    public var maxVirtualDisplays: Int
    public var activeVirtualDisplays: Int

    public init(
        driverId: String = "none",
        available: Bool = false,
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0
    ) {
        self.driverId = driverId
        self.available = available
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
    }

    private enum CodingKeys: String, CodingKey {
        case driverId, available, maxVirtualDisplays, activeVirtualDisplays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        driverId = try container.decodeIfPresent(String.self, forKey: .driverId) ?? "none"
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
    }
}

/// Response from `GET /api/screen/displays`.
public struct MultiStreamDisplaysResponse: Decodable, Equatable, Sendable {
    public var displays: [MultiStreamDisplayDto]
    public var virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto

    public init(
        displays: [MultiStreamDisplayDto] = [],
        virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto = MultiStreamVirtualDisplayDriverDto()
    ) {
        self.displays = displays
        self.virtualDisplayDriver = virtualDisplayDriver
    }

    private enum CodingKeys: String, CodingKey { case displays, virtualDisplayDriver }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displays = (try? container.decodeIfPresent([MultiStreamDisplayDto].self, forKey: .displays)) ?? []
        virtualDisplayDriver = (try? container.decodeIfPresent(
            MultiStreamVirtualDisplayDriverDto.self,
            forKey: .virtualDisplayDriver
        )) ?? MultiStreamVirtualDisplayDriverDto()
    }
}

/// Active stream summary inside `GET /api/screen` and `POST /api/screen/streams`.
public struct MultiStreamEntryDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UInt32
    public var displayId: String
    public var displayName: String
    public var isVirtualDisplay: Bool
    public var isSelf: Bool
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
        case id, displayId, displayName, isVirtualDisplay, isSelf, deviceId, deviceName
        case clientPlatform, inputMode, playerSlot, width, height, fps, codec, degradationReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UInt32.self, forKey: .id) ?? 0
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        isVirtualDisplay = try container.decodeIfPresent(Bool.self, forKey: .isVirtualDisplay) ?? false
        isSelf = try container.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        clientPlatform = try container.decodeIfPresent(String.self, forKey: .clientPlatform)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .inputMode)
        inputMode = rawMode.flatMap(StreamInputControlMode.init(rawValue:)) ?? .viewOnly
        playerSlot = try container.decodeIfPresent(Int.self, forKey: .playerSlot)
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        codec = try container.decodeIfPresent(String.self, forKey: .codec)
        degradationReason = try container.decodeIfPresent(String.self, forKey: .degradationReason)
    }
}

/// Admin-only viewer roster entry returned by Protocol 8 `GET /api/screen` (empty for Guests per D-66).
public struct MultiStreamRosterEntryDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var streamId: UInt32
    public var deviceId: String
    public var deviceName: String
    public var clientPlatform: String?
    public var displayId: String
    public var displayName: String
    public var isVirtualDisplay: Bool
    public var isSelf: Bool
    public var isAdmin: Bool
    public var inputMode: StreamInputControlMode
    public var playerSlot: Int?
    public var width: Int
    public var height: Int
    public var fps: Int
    public var codec: String?

    public var id: UInt32 {
        streamId
    }

    public init(
        streamId: UInt32,
        deviceId: String = "",
        deviceName: String = "",
        clientPlatform: String? = nil,
        displayId: String = "",
        displayName: String = "",
        isVirtualDisplay: Bool = false,
        isSelf: Bool = false,
        isAdmin: Bool = false,
        inputMode: StreamInputControlMode = .viewOnly,
        playerSlot: Int? = nil,
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        codec: String? = nil
    ) {
        self.streamId = streamId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.clientPlatform = clientPlatform
        self.displayId = displayId
        self.displayName = displayName
        self.isVirtualDisplay = isVirtualDisplay
        self.isSelf = isSelf
        self.isAdmin = isAdmin
        self.inputMode = inputMode
        self.playerSlot = playerSlot
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
    }

    private enum CodingKeys: String, CodingKey {
        case streamId, deviceId, deviceName, clientPlatform, displayId, displayName
        case isVirtualDisplay, isSelf, isAdmin, inputMode, playerSlot, width, height, fps, codec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamId = try container.decodeIfPresent(UInt32.self, forKey: .streamId) ?? 0
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        clientPlatform = try container.decodeIfPresent(String.self, forKey: .clientPlatform)
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        isVirtualDisplay = try container.decodeIfPresent(Bool.self, forKey: .isVirtualDisplay) ?? false
        isSelf = try container.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        let rawMode = try container.decodeIfPresent(String.self, forKey: .inputMode)
        inputMode = rawMode.flatMap(StreamInputControlMode.init(rawValue:)) ?? .viewOnly
        playerSlot = try container.decodeIfPresent(Int.self, forKey: .playerSlot)
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        codec = try container.decodeIfPresent(String.self, forKey: .codec)
    }
}

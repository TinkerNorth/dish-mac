// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lenient Codable response DTOs for protocol-6/7/8 screen state snapshots and Cast targets.

import Foundation

public enum ScreenEndedWhat: Equatable, Hashable, Sendable {
    case picture
    case sound

    public init?(wireName: String?) {
        switch wireName {
        case "picture": self = .picture
        case "sound": self = .sound
        default: return nil
        }
    }
}

public struct ScreenEnded: Equatable, Hashable, Sendable {
    public var reason: ScreenEndReason
    public var what: ScreenEndedWhat?
    public var app: String?
    public var epoch: UInt32

    public init(reason: ScreenEndReason, what: ScreenEndedWhat?, app: String? = nil, epoch: UInt32 = 0) {
        self.reason = reason
        self.what = what
        self.app = app
        self.epoch = epoch
    }
}

extension ScreenEnded: Decodable {
    private enum CodingKeys: String, CodingKey { case reason, what, app, epoch }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawReason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        reason = ScreenEndReason(wireName: rawReason)
        what = try ScreenEndedWhat(wireName: container.decodeIfPresent(String.self, forKey: .what))
        let rawApp = try container.decodeIfPresent(String.self, forKey: .app)
        app = (rawApp?.isEmpty ?? true) ? nil : rawApp
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
    }
}

/// Authoritative snapshot returned by `GET /api/screen`, `POST /api/screen`,
/// and `DELETE /api/screen/apps/{id}`.
public struct ScreenStateResponse: Equatable, Sendable {
    public var epoch: UInt32
    public var protocolVersion: Int?
    public var apps: [ScreenApp]
    public var app: ScreenCurrentApp?
    public var video: ScreenVideoPlace
    public var audio: ScreenAudioState
    public var stream: ScreenStreamOffer?
    public var ended: ScreenEnded?
    public var sessionMode: ScreenSessionMode?
    public var onGameExit: String?
    public var cursorSeparate: Bool
    public var multiStream: MultiStreamMetaDto?
    public var capacity: MultiStreamCapacityDto?
    public var displays: [MultiStreamDisplayDto]
    public var streams: [MultiStreamEntryDto]
    public var roster: [MultiStreamRosterEntryDto]

    public init(
        epoch: UInt32 = 0,
        protocolVersion: Int? = nil,
        apps: [ScreenApp] = [],
        app: ScreenCurrentApp? = nil,
        video: ScreenVideoPlace = .none,
        audio: ScreenAudioState = ScreenAudioState(),
        stream: ScreenStreamOffer? = nil,
        ended: ScreenEnded? = nil,
        sessionMode: ScreenSessionMode? = nil,
        onGameExit: String? = nil,
        cursorSeparate: Bool = false,
        multiStream: MultiStreamMetaDto? = nil,
        capacity: MultiStreamCapacityDto? = nil,
        displays: [MultiStreamDisplayDto] = [],
        streams: [MultiStreamEntryDto] = [],
        roster: [MultiStreamRosterEntryDto] = []
    ) {
        self.epoch = epoch
        self.protocolVersion = protocolVersion
        self.apps = apps
        self.app = app
        self.video = video
        self.audio = audio
        self.stream = stream
        self.ended = ended
        self.sessionMode = sessionMode
        self.onGameExit = onGameExit
        self.cursorSeparate = cursorSeparate
        self.multiStream = multiStream
        self.capacity = capacity
        self.displays = displays
        self.streams = streams
        self.roster = roster
    }
}

extension ScreenStateResponse: Decodable {
    private enum CodingKeys: String, CodingKey {
        case epoch, protocolVersion, apps, app, video, audio, stream, ended
        case sessionMode, onGameExit, cursorSeparate
        case multiStream, capacity, displays, streams, roster
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        apps = try container.decodeIfPresent([ScreenApp].self, forKey: .apps) ?? []
        app = try container.decodeIfPresent(ScreenCurrentApp.self, forKey: .app)
        video = try container.decodeIfPresent(ScreenVideoPlace.self, forKey: .video) ?? .none
        audio = try container.decodeIfPresent(ScreenAudioState.self, forKey: .audio) ?? ScreenAudioState()
        stream = try? container.decodeIfPresent(ScreenStreamOffer.self, forKey: .stream)
        ended = try container.decodeIfPresent(ScreenEnded.self, forKey: .ended)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .sessionMode)
        sessionMode = rawMode.flatMap(ScreenSessionMode.init(rawValue:))
        onGameExit = try container.decodeIfPresent(String.self, forKey: .onGameExit)
        cursorSeparate = try container.decodeIfPresent(Bool.self, forKey: .cursorSeparate) ?? false

        let meta = try? container.decodeIfPresent(MultiStreamMetaDto.self, forKey: .multiStream)
        multiStream = meta
        let topDisplays = (try? container.decodeIfPresent([MultiStreamDisplayDto].self, forKey: .displays)) ?? []
        let resolvedDisplays = (meta?.displays.isEmpty == false ? meta?.displays : nil) ?? topDisplays
        displays = resolvedDisplays

        let topStreams = (try? container.decodeIfPresent([MultiStreamEntryDto].self, forKey: .streams)) ?? []
        let rawStreams = (meta?.streams.isEmpty == false ? meta?.streams : nil) ?? topStreams
        let resolvedStreams = Self.reconcileStreams(
            rawStreams,
            displays: resolvedDisplays,
            selfStreamId: stream?.id
        )
        streams = resolvedStreams

        let topRoster = (try? container.decodeIfPresent([MultiStreamRosterEntryDto].self, forKey: .roster)) ?? []
        roster = Self.reconcileRoster(topRoster: topRoster, streams: resolvedStreams)

        let explicitCapacity = try? container.decodeIfPresent(MultiStreamCapacityDto.self, forKey: .capacity)
        capacity = explicitCapacity ?? meta.map {
            MultiStreamCapacityDto(
                activeStreams: resolvedStreams.count,
                maxStreams: $0.maxStreams,
                activeVirtualDisplays: $0.activeVirtualDisplays,
                maxVirtualDisplays: $0.maxVirtualDisplays
            )
        }
    }

    private static func reconcileStreams(
        _ rawStreams: [MultiStreamEntryDto],
        displays: [MultiStreamDisplayDto],
        selfStreamId: UInt32?
    ) -> [MultiStreamEntryDto] {
        let displayNames = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.name) })
        return rawStreams.map { entry in
            var resolved = entry
            if !resolved.isSelf, let selfStreamId, resolved.id == selfStreamId {
                resolved.isSelf = true
            }
            if resolved.displayName.isEmpty, let label = displayNames[resolved.displayId], !label.isEmpty {
                resolved.displayName = label
            }
            return resolved
        }
    }

    private static func reconcileRoster(
        topRoster: [MultiStreamRosterEntryDto],
        streams: [MultiStreamEntryDto]
    ) -> [MultiStreamRosterEntryDto] {
        if !topRoster.isEmpty {
            return topRoster
        }
        let hasAdminIdentity = streams.contains { !$0.deviceId.isEmpty || !$0.deviceName.isEmpty }
        guard hasAdminIdentity else { return [] }
        return streams.map(MultiStreamRosterEntryDto.init(from:))
    }
}

/// Response from `GET /api/screen/library` (Protocol 7 full local app catalog).
public struct ScreenLibraryResponse: Decodable, Equatable, Sendable {
    public var epoch: UInt32
    public var apps: [ScreenApp]

    public init(epoch: UInt32 = 0, apps: [ScreenApp] = []) {
        self.epoch = epoch
        self.apps = apps
    }

    private enum CodingKeys: String, CodingKey { case epoch, apps }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        apps = try container.decodeIfPresent([ScreenApp].self, forKey: .apps) ?? []
    }
}

/// Native Dish TV app detected alongside a Cast target (D-109 deduplication).
public struct NativeDishTargetInfo: Codable, Equatable, Hashable, Sendable {
    public var deviceId: String
    public var name: String
    public var online: Bool
    public var platform: String

    public init(deviceId: String, name: String, online: Bool = true, platform: String = "") {
        self.deviceId = deviceId
        self.name = name
        self.online = online
        self.platform = platform
    }

    private enum CodingKeys: String, CodingKey { case deviceId, name, online, platform }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? false
        platform = try container.decodeIfPresent(String.self, forKey: .platform) ?? ""
    }
}

/// Chromecast receiver telemetry HUD mode (`POST /api/screen/overlay`).
public enum ScreenCastOverlayMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off
    case intro
    case pinned
}

public struct ScreenTarget: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var model: String
    public var capabilityTier: String?
    public var nativeDish: NativeDishTargetInfo?

    public init(
        id: String,
        kind: String = "cast",
        name: String,
        model: String = "",
        capabilityTier: String? = nil,
        nativeDish: NativeDishTargetInfo? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
        self.capabilityTier = capabilityTier
        self.nativeDish = nativeDish
    }

    private enum CodingKeys: String, CodingKey { case id, kind, name, model, capabilityTier, nativeDish }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "cast"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        capabilityTier = try container.decodeIfPresent(String.self, forKey: .capabilityTier)
        nativeDish = try? container.decodeIfPresent(NativeDishTargetInfo.self, forKey: .nativeDish)
    }
}

public struct ScreenTargetsResponse: Decodable, Equatable, Sendable {
    public var searching: Bool
    public var castBlocked: Bool
    public var targets: [ScreenTarget]

    public init(searching: Bool = false, castBlocked: Bool = false, targets: [ScreenTarget] = []) {
        self.searching = searching
        self.castBlocked = castBlocked
        self.targets = targets
    }

    private enum CodingKeys: String, CodingKey { case searching, castBlocked, targets }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searching = try container.decodeIfPresent(Bool.self, forKey: .searching) ?? false
        castBlocked = try container.decodeIfPresent(Bool.self, forKey: .castBlocked) ?? false
        targets = try container.decodeIfPresent([ScreenTarget].self, forKey: .targets) ?? []
    }
}

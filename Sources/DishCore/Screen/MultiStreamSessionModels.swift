// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Privacy-safe Protocol 8 multi-stream session summary (`sessions[]`) and
// `GET /api/screen/streams` response DTOs (`ERR-WIRE-07`, `ERR-WIRE-09`).

import Foundation

/// Protocol 8 caller privilege role (`"admin" | "guest"`, default `"guest"`).
public enum MultiStreamCallerRole: String, Codable, Equatable, Hashable, Sendable {
    case admin
    case guest

    public init(wireName: String?) {
        self = wireName == "admin" ? .admin : .guest
    }
}

/// Nested active-app summary inside `multiStream.sessions[]`.
public struct MultiStreamSessionAppDto: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var state: String

    public init(id: String = "", name: String = "", state: String = "") {
        self.id = id
        self.name = name
        self.state = state
    }

    private enum CodingKeys: String, CodingKey { case id, name, state }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
    }
}

/// Privacy-safe active session summary in `GET /api/screen` `multiStream.sessions[]`.
/// Never carries peer device names, IPs, or secrets (`ERR-WIRE-07`).
public struct MultiStreamSessionSummaryDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var displayId: String
    public var displayLabel: String
    public var displayKind: String
    public var activeApp: MultiStreamSessionAppDto?
    public var viewerCount: Int
    public var joinable: Bool
    public var isOwn: Bool
    public var hasAudio: Bool
    public var includesCast: Bool
    public var castTargetName: String?

    public var id: String {
        displayId
    }

    public init(
        displayId: String,
        displayLabel: String = "",
        displayKind: String = "physical",
        activeApp: MultiStreamSessionAppDto? = nil,
        viewerCount: Int = 0,
        joinable: Bool = true,
        isOwn: Bool = false,
        hasAudio: Bool = false,
        includesCast: Bool = false,
        castTargetName: String? = nil
    ) {
        self.displayId = displayId
        self.displayLabel = displayLabel
        self.displayKind = displayKind
        self.activeApp = activeApp
        self.viewerCount = viewerCount
        self.joinable = joinable
        self.isOwn = isOwn
        self.hasAudio = hasAudio
        self.includesCast = includesCast
        self.castTargetName = castTargetName
    }

    private enum CodingKeys: String, CodingKey {
        case displayId, displayLabel, displayKind, activeApp, viewerCount
        case joinable, isOwn, hasAudio, includesCast, castTargetName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        displayLabel = try container.decodeIfPresent(String.self, forKey: .displayLabel) ?? ""
        displayKind = try container.decodeIfPresent(String.self, forKey: .displayKind) ?? "physical"
        activeApp = try? container.decodeIfPresent(MultiStreamSessionAppDto.self, forKey: .activeApp)
        viewerCount = try container.decodeIfPresent(Int.self, forKey: .viewerCount) ?? 0
        joinable = try container.decodeIfPresent(Bool.self, forKey: .joinable) ?? true
        isOwn = try container.decodeIfPresent(Bool.self, forKey: .isOwn) ?? false
        hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        includesCast = try container.decodeIfPresent(Bool.self, forKey: .includesCast) ?? false
        castTargetName = try container.decodeIfPresent(String.self, forKey: .castTargetName)
    }
}

/// Response from `GET /api/screen/streams` (sole client roster endpoint, `ERR-WIRE-09`).
public struct MultiStreamStreamsResponse: Decodable, Equatable, Sendable {
    public var epoch: UInt32
    public var callerRole: MultiStreamCallerRole
    public var panicMutedGuests: Bool
    public var streams: [MultiStreamEntryDto]
    public var displays: [MultiStreamDisplayDto]
    public var sessions: [MultiStreamSessionSummaryDto]

    public init(
        epoch: UInt32 = 0,
        callerRole: MultiStreamCallerRole = .guest,
        panicMutedGuests: Bool = false,
        streams: [MultiStreamEntryDto] = [],
        displays: [MultiStreamDisplayDto] = [],
        sessions: [MultiStreamSessionSummaryDto] = []
    ) {
        self.epoch = epoch
        self.callerRole = callerRole
        self.panicMutedGuests = panicMutedGuests
        self.streams = streams
        self.displays = displays
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case epoch, callerRole, panicMutedGuests, streams, displays, sessions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        let rawRole = try container.decodeIfPresent(String.self, forKey: .callerRole)
        callerRole = MultiStreamCallerRole(wireName: rawRole)
        panicMutedGuests = try container.decodeIfPresent(Bool.self, forKey: .panicMutedGuests) ?? false
        streams = (try? container.decodeIfPresent([MultiStreamEntryDto].self, forKey: .streams)) ?? []
        displays = (try? container.decodeIfPresent([MultiStreamDisplayDto].self, forKey: .displays)) ?? []
        sessions = (try? container.decodeIfPresent([MultiStreamSessionSummaryDto].self, forKey: .sessions)) ?? []
    }
}

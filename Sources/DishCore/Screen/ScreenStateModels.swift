// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lenient Codable response DTOs for protocol-6 screen state snapshots and Cast targets.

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
    public var apps: [ScreenApp]
    public var app: ScreenCurrentApp?
    public var video: ScreenVideoPlace
    public var audio: ScreenAudioState
    public var stream: ScreenStreamOffer?
    public var ended: ScreenEnded?
    public var sessionMode: ScreenSessionMode?
    public var onGameExit: String?
    public var cursorSeparate: Bool

    public init(
        epoch: UInt32 = 0,
        apps: [ScreenApp] = [],
        app: ScreenCurrentApp? = nil,
        video: ScreenVideoPlace = .none,
        audio: ScreenAudioState = ScreenAudioState(),
        stream: ScreenStreamOffer? = nil,
        ended: ScreenEnded? = nil,
        sessionMode: ScreenSessionMode? = nil,
        onGameExit: String? = nil,
        cursorSeparate: Bool = false
    ) {
        self.epoch = epoch
        self.apps = apps
        self.app = app
        self.video = video
        self.audio = audio
        self.stream = stream
        self.ended = ended
        self.sessionMode = sessionMode
        self.onGameExit = onGameExit
        self.cursorSeparate = cursorSeparate
    }
}

extension ScreenStateResponse: Decodable {
    private enum CodingKeys: String, CodingKey {
        case epoch, apps, app, video, audio, stream, ended, sessionMode, onGameExit, cursorSeparate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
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

public struct ScreenTarget: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var model: String

    public init(id: String, kind: String = "cast", name: String, model: String = "") {
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
    }

    private enum CodingKeys: String, CodingKey { case id, kind, name, model }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "cast"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
    }
}

public struct ScreenTargetsResponse: Decodable, Equatable, Sendable {
    public var searching: Bool
    public var targets: [ScreenTarget]

    public init(searching: Bool = false, targets: [ScreenTarget] = []) {
        self.searching = searching
        self.targets = targets
    }

    private enum CodingKeys: String, CodingKey { case searching, targets }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searching = try container.decodeIfPresent(Bool.self, forKey: .searching) ?? false
        targets = try container.decodeIfPresent([ScreenTarget].self, forKey: .targets) ?? []
    }
}

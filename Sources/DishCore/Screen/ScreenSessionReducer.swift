// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure Protocol v6/7 + v8 + Moonlight Screen Session reducer (arch/03 Phase 0,
// MS-MAC-01..06, ERR-WIRE-05..13). Guarantees HTTP 201 direct media open,
// Guest GET /api/screen immunity, SCREEN_NOT_GRANTED-only grant revocation,
// omit-app on attach, safe HTTP 409 conflict surfacing, and unified Leave.

import Foundation

/// Fleet-converged Protocol 8 audio route alias matching `dish-ios`.
public typealias ScreenAudioRouteV8 = MultiStreamAudioRoute

/// Protocol 8 audio capture source selector (`ERR-WIRE-08`, `D-110`).
public enum ScreenAudioSourceV8: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case systemDefault = "system_default"
    case appProcess = "app_process"
    case excludeVoice = "exclude_voice"

    public init(wireName: String?) {
        switch wireName {
        case "app_process": self = .appProcess
        case "exclude_voice": self = .excludeVoice
        default: self = .systemDefault
        }
    }
}

/// Single source of truth for WHO owns the local media lane on one PC.
public enum ActiveMediaOwnership: Equatable, Hashable, Sendable {
    case none
    case legacy(streamId: UInt32, video: Bool, audio: Bool, audioRoute: ScreenAudioRoute)
    case v8(streamId: UInt32, displayId: String?, audioRoute: MultiStreamAudioRoute)
    case moonlight(hostId: String, appId: String?)
}

/// Truthful primary Play CTA derived from `ScreenPcState` (`D-112`, `MS-MAC-06`).
public enum ScreenPlayCtaKind: Equatable, Hashable, Sendable {
    case play
    case returnToStream
    case joinStream
    case moveScreenHere
    case openCastRemote
}

/// Join-choice selection made by the user in `MultiStreamJoinPopover`.
public enum MultiStreamJoinSelection: Equatable, Hashable, Sendable {
    case attach(displayId: String)
    case createVirtual(appId: String?)
    case physicalDisplay(displayId: String, appId: String?)
    case takeOver(appId: String?)
}

/// HTTP operation context for structured v8 error handling.
public enum ScreenHttpOperation: Equatable, Hashable, Sendable {
    case createStream
    case patchStream
    case deleteStream
    case fetchState
    case fetchDisplays
    case fetchStreams
}

/// Explicit non-destructive conflict recovery surfaced on HTTP 409/503 (`MS-MAC-05`).
public struct MultiStreamConflictNotice: Equatable, Hashable, Sendable {
    public let code: String
    public let message: String
    public let fallbackAttachDisplayId: String?
    public let maxVirtualDisplays: Int?
    public let installedVersion: String?
    public let bundledVersion: String?

    public init(
        code: String,
        message: String,
        fallbackAttachDisplayId: String? = nil,
        maxVirtualDisplays: Int? = nil,
        installedVersion: String? = nil,
        bundledVersion: String? = nil
    ) {
        self.code = code
        self.message = message
        self.fallbackAttachDisplayId = fallbackAttachDisplayId
        self.maxVirtualDisplays = maxVirtualDisplays
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
    }
}

/// Pure per-PC Screen control-plane state.
public struct ScreenPcState: Equatable, Sendable {
    public var speaksProtocol8: Bool
    public var screenGranted: Bool
    public var serverSnapshot: ScreenStateResponse?
    public var displays: [MultiStreamDisplayDto]
    public var virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto
    public var maxVirtualDisplays: Int
    public var activeVirtualDisplays: Int
    public var ownership: ActiveMediaOwnership
    public var pendingPlayAppId: String?
    public var joinConflict: MultiStreamConflictNotice?

    public init(
        speaksProtocol8: Bool = false,
        screenGranted: Bool = false,
        serverSnapshot: ScreenStateResponse? = nil,
        displays: [MultiStreamDisplayDto] = [],
        virtualDisplayDriver: MultiStreamVirtualDisplayDriverDto = MultiStreamVirtualDisplayDriverDto(),
        maxVirtualDisplays: Int = 0,
        activeVirtualDisplays: Int = 0,
        ownership: ActiveMediaOwnership = .none,
        pendingPlayAppId: String? = nil,
        joinConflict: MultiStreamConflictNotice? = nil
    ) {
        self.speaksProtocol8 = speaksProtocol8
        self.screenGranted = screenGranted
        self.serverSnapshot = serverSnapshot
        self.displays = displays
        self.virtualDisplayDriver = virtualDisplayDriver
        self.maxVirtualDisplays = maxVirtualDisplays
        self.activeVirtualDisplays = activeVirtualDisplays
        self.ownership = ownership
        self.pendingPlayAppId = pendingPlayAppId
        self.joinConflict = joinConflict
    }

    public var isSelfStreaming: Bool {
        switch ownership {
        case .none:
            serverSnapshot?.video == .selfDevice
                || (serverSnapshot?.streams.contains(where: \.isSelf) ?? false)
        case let .legacy(_, video, _, _):
            video
        case .v8, .moonlight:
            true
        }
    }

    /// Unused physical monitors available for `"Start new screen"` without needing a virtual display driver.
    public var unusedPhysicalDisplays: [MultiStreamDisplayDto] {
        let source = displays.isEmpty ? (serverSnapshot?.displays ?? []) : displays
        return source.filter { !$0.isVirtual && $0.activeStreamCount == 0 }
    }

    /// Authoritative total active viewers across Guest-safe fields (`MS-MAC-06`).
    public var activeViewerCount: Int {
        let meta = serverSnapshot?.multiStream
        let fromMeta = max(meta?.activeViewerCount ?? 0, meta?.activeVideoStreams ?? 0)
        let fromDisplays = (displays.isEmpty ? (serverSnapshot?.displays ?? []) : displays)
            .reduce(0) { $0 + max(0, $1.activeStreamCount) }
        let fromSessions = (meta?.sessions ?? []).reduce(0) { $0 + max(0, $1.viewerCount) }
        let fromStreams = serverSnapshot?.streams.count ?? 0
        let fromRoster = serverSnapshot?.roster.count ?? 0
        return max(fromMeta, max(fromDisplays, max(fromSessions, max(fromStreams, fromRoster))))
    }

    /// True whenever another device is actively streaming on this PC (Guest-safe, `MS-MAC-02`).
    public var hasOtherActiveStream: Bool {
        guard let snap = serverSnapshot else { return false }
        if snap.video == .other {
            return true
        }
        if (snap.multiStream?.otherActiveVideoStreams ?? 0) > 0 {
            return true
        }
        if snap.streams.contains(where: { !$0.isSelf }) {
            return true
        }
        if (snap.multiStream?.sessions ?? []).contains(where: { !$0.isOwn && $0.viewerCount > 0 }) {
            return true
        }
        let ownDisplayId: String? = switch ownership {
        case let .v8(_, displayId, _): displayId
        default: snap.streams.first(where: \.isSelf)?.displayId
        }
        let activeDisplays = displays.isEmpty ? snap.displays : displays
        return activeDisplays.contains { display in
            display.activeStreamCount > 0 && display.id != ownDisplayId
        }
    }

    /// Canonical snake_case reason when creating a virtual display is unavailable (`ERR-WIRE-06`).
    public var resolvedVirtualUnavailableReason: String? {
        if let wire = serverSnapshot?.multiStream?.virtualDisplayUnavailableReason, !wire.isEmpty {
            return wire
        }
        if !virtualDisplayDriver.available {
            return virtualDisplayDriver.versionState == "unhealthy" ? "driver_unhealthy" : "driver_not_installed"
        }
        if virtualDisplayDriver.versionState == "outdated" {
            return "driver_outdated"
        }
        if virtualDisplayDriver.versionState == "unhealthy" {
            return "driver_unhealthy"
        }
        let cap = maxVirtualDisplays > 0
            ? maxVirtualDisplays
            : (serverSnapshot?.multiStream?.maxVirtualDisplays ?? 0)
        let active = activeVirtualDisplays > 0
            ? activeVirtualDisplays
            : (serverSnapshot?.multiStream?.activeVirtualDisplays ?? 0)
        if cap > 0, active >= cap {
            return "limit_reached"
        }
        return nil
    }

    /// True if a new virtual display can be created right now (`ERR-WIRE-10`: `"current"` or `"newer"`).
    public var canCreateVirtualDisplay: Bool {
        if let explicit = serverSnapshot?.multiStream?.canCreateVirtualDisplay {
            return explicit
        }
        let readyState = virtualDisplayDriver.versionState == "current"
            || virtualDisplayDriver.versionState == "newer"
            || virtualDisplayDriver.versionState == nil
        let cap = maxVirtualDisplays > 0
            ? maxVirtualDisplays
            : (serverSnapshot?.multiStream?.maxVirtualDisplays ?? 0)
        let active = activeVirtualDisplays > 0
            ? activeVirtualDisplays
            : (serverSnapshot?.multiStream?.activeVirtualDisplays ?? 0)
        return virtualDisplayDriver.available && readyState && (cap == 0 || active < cap)
    }

    /// True if either a virtual display or an unused physical display can start a separate screen.
    public var canStartSeparateScreen: Bool {
        if let explicit = serverSnapshot?.multiStream?.canStartSeparateScreen {
            return explicit
        }
        return canCreateVirtualDisplay || !unusedPhysicalDisplays.isEmpty
    }

    /// Canonical snake_case reason when no separate screen is possible (`ERR-WIRE-06`).
    public var resolvedSeparateScreenReason: String? {
        guard !canStartSeparateScreen else { return nil }
        if let wire = serverSnapshot?.multiStream?.separateScreenReason, !wire.isEmpty {
            return wire
        }
        return resolvedVirtualUnavailableReason ?? "single_display_only"
    }

    /// Truthful primary Play CTA for Home / PC Detail / Library / Play menu (`MS-MAC-06`).
    public var playCta: ScreenPlayCtaKind {
        if isSelfStreaming {
            return .returnToStream
        }
        if case .cast = serverSnapshot?.video {
            return .openCastRemote
        }
        if hasOtherActiveStream {
            return speaksProtocol8 ? .joinStream : .moveScreenHere
        }
        return .play
    }
}

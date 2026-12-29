// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Authoritative single owner of the active Play Window (MAC-P0-1).
package enum ActivePlaySession: Equatable, Sendable {
    case none
    case satellite(connectionId: String)
    case moonlight(MoonlightPlayContext)

    package var connectionId: String? {
        switch self {
        case .none: nil
        case let .satellite(id): id
        case let .moonlight(context): context.hostId
        }
    }
}

/// Actionable single-fix Play Window diagnostic state (M-06 / D-102).
package enum StreamActiveDiagnostic: Equatable, Sendable {
    case udpMediaBlocked(port: Int)
    case headlessMonitorOff
    case congestion
    case decoderFallbackFailed(codecName: String)
}

/// Pending Protocol 8 multi-stream join prompt when a PC already has an active viewer.
package struct MultiStreamJoinPrompt: Equatable, Sendable {
    package let connectionId: String
    package let pcName: String
    package let appId: String?
    package let activeDisplayId: String
    package let activeDisplayName: String
    package let canCreateVirtual: Bool
    package let canTakeOver: Bool
    package let activeStreams: Int
    package let maxStreams: Int
    package let hasBoundGamepad: Bool
    package let anotherScreenInteractive: Bool
    package let unusedPhysicalDisplays: [MultiStreamDisplayDto]
    package let virtualUnavailableReason: String?
    package let separateScreenReason: String?
    package let callerRole: MultiStreamCallerRole
    package let activeViewerCount: Int

    package init(
        connectionId: String,
        pcName: String,
        appId: String?,
        activeDisplayId: String,
        activeDisplayName: String,
        canCreateVirtual: Bool,
        canTakeOver: Bool,
        activeStreams: Int,
        maxStreams: Int,
        hasBoundGamepad: Bool,
        anotherScreenInteractive: Bool,
        unusedPhysicalDisplays: [MultiStreamDisplayDto] = [],
        virtualUnavailableReason: String? = nil,
        separateScreenReason: String? = nil,
        callerRole: MultiStreamCallerRole = .guest,
        activeViewerCount: Int = 1
    ) {
        self.connectionId = connectionId
        self.pcName = pcName
        self.appId = appId
        self.activeDisplayId = activeDisplayId
        self.activeDisplayName = activeDisplayName
        self.canCreateVirtual = canCreateVirtual
        self.canTakeOver = canTakeOver
        self.activeStreams = activeStreams
        self.maxStreams = maxStreams
        self.hasBoundGamepad = hasBoundGamepad
        self.anotherScreenInteractive = anotherScreenInteractive
        self.unusedPhysicalDisplays = unusedPhysicalDisplays
        self.virtualUnavailableReason = virtualUnavailableReason
        self.separateScreenReason = separateScreenReason
        self.callerRole = callerRole
        self.activeViewerCount = max(1, activeViewerCount)
    }
}

/// Toast event emitted when a Cast target disappears (`404 unknownTarget`).
package struct CastTargetGoneNotice: Equatable, Sendable {
    package let connectionId: String
    package let targetId: String
    package let targetName: String

    package init(connectionId: String, targetId: String, targetName: String) {
        self.connectionId = connectionId
        self.targetId = targetId
        self.targetName = targetName
    }
}

/// Per-PC snapshot exposed to narrow `@Observable` UI slices.
package struct PcScreenSnapshot: Equatable, Sendable {
    package var connectionId: String
    package var access: ScreenAccessFacts
    package var state: ScreenStateResponse?
    package var localEnding: LocalPictureEnding?
    package var pendingTileAppId: String?
    package var closingAppId: String?
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var couldntPlaySound: Bool
    package var soundOffBannerActive: Bool
    package var targets: [ScreenTarget]
    package var targetsSearching: Bool
    package var castBlocked: Bool
    package var castOverlayMode: ScreenCastOverlayMode

    package init(
        connectionId: String,
        access: ScreenAccessFacts = ScreenAccessFacts(),
        state: ScreenStateResponse? = nil,
        localEnding: LocalPictureEnding? = nil,
        pendingTileAppId: String? = nil,
        closingAppId: String? = nil,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        couldntPlaySound: Bool = false,
        soundOffBannerActive: Bool = false,
        targets: [ScreenTarget] = [],
        targetsSearching: Bool = false,
        castBlocked: Bool = false,
        castOverlayMode: ScreenCastOverlayMode = .intro
    ) {
        self.connectionId = connectionId
        self.access = access
        self.state = state
        self.localEnding = localEnding
        self.pendingTileAppId = pendingTileAppId
        self.closingAppId = closingAppId
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.couldntPlaySound = couldntPlaySound
        self.soundOffBannerActive = soundOffBannerActive
        self.targets = targets
        self.targetsSearching = targetsSearching
        self.castBlocked = castBlocked
        self.castOverlayMode = castOverlayMode
    }
}

/// Narrow observable state for the D-94 dedicated Play window.
package struct PlayWindowFacts: Equatable, Sendable {
    package var isOpen: Bool
    package var connectionId: String?
    package var pcName: String
    package var appId: String?
    package var appName: String
    package var isDesktop: Bool
    package var isStarting: Bool
    package var isStoppedResponding: Bool
    package var isCaptureBlocked: Bool
    package var hasFirstPicture: Bool
    package var closingAppName: String?
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var audioRoute: ScreenAudioRoute?
    package var audioOn: ScreenAudioPlace
    package var hostSoundSupported: Bool
    package var couldntPlaySound: Bool
    package var soundOffBannerActive: Bool
    package var telemetry: ScreenMediaTelemetry
    package var sessionMode: ScreenSessionMode
    package var isMoonlight: Bool
    package var switchableApps: [ScreenApp]
    package var quickSettings: StreamQuickSettings
    package var liveReconfigureState: StreamLiveReconfigureState
    package var liveReconfigureHelperNote: String?
    package var hostCapabilities: StreamHostCapabilityGate
    package var displayMetrics: ScreenDisplayMetrics
    package var clipboardSyncEnabled: Bool
    package var swapCommandControl: Bool
    package var audioStream: PlayAudioStreamFacts
    package var activeDiagnostic: StreamActiveDiagnostic?
    package var streamId: UInt32?
    package var inputControlMode: StreamInputControlMode?
    package var playerSlot: Int?
    package var activeDisplayId: String?
    package var displays: [MultiStreamDisplayDto]
    package var streams: [MultiStreamEntryDto]
    package var roster: [MultiStreamRosterEntryDto]
    package var panicMuteActive: Bool
    package var multiStreamInfoBanner: String?
    package var callerRole: MultiStreamCallerRole
    package var activeViewerCount: Int
    package var isMultiStreamEnabled: Bool
    package var multiStreamConflict: MultiStreamConflictNotice?

    package init(
        isOpen: Bool = false,
        connectionId: String? = nil,
        pcName: String = "",
        appId: String? = nil,
        appName: String = "",
        isDesktop: Bool = true,
        isStarting: Bool = false,
        isStoppedResponding: Bool = false,
        isCaptureBlocked: Bool = false,
        hasFirstPicture: Bool = false,
        closingAppName: String? = nil,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        audioRoute: ScreenAudioRoute? = .picture,
        audioOn: ScreenAudioPlace = .none,
        hostSoundSupported: Bool = true,
        couldntPlaySound: Bool = false,
        soundOffBannerActive: Bool = false,
        telemetry: ScreenMediaTelemetry = ScreenMediaTelemetry(),
        sessionMode: ScreenSessionMode = .game,
        isMoonlight: Bool = false,
        switchableApps: [ScreenApp] = [],
        quickSettings: StreamQuickSettings = StreamQuickSettings(),
        liveReconfigureState: StreamLiveReconfigureState = .idle,
        liveReconfigureHelperNote: String? = nil,
        hostCapabilities: StreamHostCapabilityGate = .unrestricted,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        clipboardSyncEnabled: Bool = false,
        swapCommandControl: Bool = false,
        audioStream: PlayAudioStreamFacts = PlayAudioStreamFacts(),
        activeDiagnostic: StreamActiveDiagnostic? = nil,
        streamId: UInt32? = nil,
        inputControlMode: StreamInputControlMode? = nil,
        playerSlot: Int? = nil,
        activeDisplayId: String? = nil,
        displays: [MultiStreamDisplayDto] = [],
        streams: [MultiStreamEntryDto] = [],
        roster: [MultiStreamRosterEntryDto] = [],
        panicMuteActive: Bool = false,
        multiStreamInfoBanner: String? = nil,
        callerRole: MultiStreamCallerRole = .guest,
        activeViewerCount: Int = 1,
        isMultiStreamEnabled: Bool = false,
        multiStreamConflict: MultiStreamConflictNotice? = nil
    ) {
        self.isOpen = isOpen
        self.connectionId = connectionId
        self.pcName = pcName
        self.appId = appId
        self.appName = appName
        self.isDesktop = isDesktop
        self.isStarting = isStarting
        self.isStoppedResponding = isStoppedResponding
        self.isCaptureBlocked = isCaptureBlocked
        self.hasFirstPicture = hasFirstPicture
        self.closingAppName = closingAppName
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.audioRoute = audioRoute
        self.audioOn = audioOn
        self.hostSoundSupported = hostSoundSupported
        self.couldntPlaySound = couldntPlaySound
        self.soundOffBannerActive = soundOffBannerActive
        self.telemetry = telemetry
        self.sessionMode = sessionMode
        self.isMoonlight = isMoonlight
        self.switchableApps = switchableApps
        self.quickSettings = quickSettings
        self.liveReconfigureState = liveReconfigureState
        self.liveReconfigureHelperNote = liveReconfigureHelperNote
        self.hostCapabilities = hostCapabilities
        self.displayMetrics = displayMetrics
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.swapCommandControl = swapCommandControl
        self.audioStream = audioStream
        self.activeDiagnostic = activeDiagnostic
        self.streamId = streamId
        self.inputControlMode = inputControlMode
        self.playerSlot = playerSlot
        self.activeDisplayId = activeDisplayId
        self.displays = displays
        self.streams = streams
        self.roster = roster
        self.panicMuteActive = panicMuteActive
        self.multiStreamInfoBanner = multiStreamInfoBanner
        self.callerRole = callerRole
        self.activeViewerCount = max(1, activeViewerCount)
        self.isMultiStreamEnabled = isMultiStreamEnabled
        self.multiStreamConflict = multiStreamConflict
    }
}

/// Narrow observable state for menu bar & Dock while holding PC sound alone.
package struct MenuBarSoundFacts: Equatable, Sendable {
    package var connectionId: String?
    package var pcName: String?
    package var isHoldingSoundAlone: Bool

    package init(connectionId: String? = nil, pcName: String? = nil, isHoldingSoundAlone: Bool = false) {
        self.connectionId = connectionId
        self.pcName = pcName
        self.isHoldingSoundAlone = isHoldingSoundAlone
    }
}

/// Composite key ensuring a given `(connectionId, streamId)` is opened at most
/// once per viewer salt (prevents AEAD nonce reuse on concurrent refreshes).
struct OpenedStreamKey: Hashable, Sendable {
    let connectionId: String
    let streamId: UInt32
}

/// Last observed link/grant state per pooled connection for edge detection.
struct ObservedConnectionState: Equatable {
    var state: SessionState
    var screenGranted: Bool
}

/// Tracks an in-flight polite app close (`DELETE /api/screen/apps/{id}`).
struct ClosingAppTracker {
    let appId: String
    let appName: String
    let startedAt: Date
    var sawClosingTrue: Bool
    var deleteCompleted: Bool
}

/// Metadata for an active Moonlight-family stream shown in the unified Play Window.
package struct MoonlightPlayContext: Equatable, Sendable {
    package var hostId: String
    package var pcName: String
    package var appId: String
    package var appName: String
    package var isDesktop: Bool
    package var switchableApps: [ScreenApp]
    package var quickSettings: StreamQuickSettings

    package init(
        hostId: String,
        pcName: String,
        appId: String,
        appName: String,
        isDesktop: Bool,
        switchableApps: [ScreenApp],
        quickSettings: StreamQuickSettings
    ) {
        self.hostId = hostId
        self.pcName = pcName
        self.appId = appId
        self.appName = appName
        self.isDesktop = isDesktop
        self.switchableApps = switchableApps
        self.quickSettings = quickSettings
    }
}

/// Atomic per-PC Protocol 8 stream record replacing 5 parallel dictionaries
/// so every teardown clears stream ID, details, audio route, and channel counts together.
package struct ActiveV8StreamState: Equatable, Sendable {
    package var streamId: UInt32
    package var displayId: String?
    package var details: MultiStreamEntryDto?
    package var audioRoute: MultiStreamAudioRoute
    package var audioChannels: Int?
    package var capturedChannels: Int?

    package init(
        streamId: UInt32,
        displayId: String? = nil,
        details: MultiStreamEntryDto? = nil,
        audioRoute: MultiStreamAudioRoute = .withStream,
        audioChannels: Int? = nil,
        capturedChannels: Int? = nil
    ) {
        self.streamId = streamId
        self.displayId = displayId
        self.details = details
        self.audioRoute = audioRoute
        self.audioChannels = audioChannels
        self.capturedChannels = capturedChannels
    }
}

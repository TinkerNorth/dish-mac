// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure decisions matching `dish-design/docs/states/play-states.md` and
// `decisions/D-094-desktop-play-surface.md`: status priority (`A1`–`A34`),
// action visibility, sparse write deltas ("From an act to the wire"),
// sound-ended toasts, orphaned self-viewing cleanup, and Play pill visibility.

import Foundation

/// Capabilities and session-grant truth for one PC's screen and sound.
public struct ScreenAccessFacts: Equatable, Sendable {
    /// False on a Satellite older than protocol 6 (no `host.screen` block).
    public var hostScreenPresent: Bool
    public var hostScreenSupported: Bool
    public var hostScreenAvailable: Bool
    public var hostSoundSupported: Bool
    public var hostSoundAvailable: Bool
    public var screenGranted: Bool
    /// Protocol-constant deny reason (`disabledByHost`, `notSupported`, `backendUnavailable`, ...).
    public var screenDenyReason: String?
    /// Additive D-95 host display/sound strategy & encoder metadata (`nil` on older Satellites).
    public var hostPipeline: HostPipelineCapabilities?

    public init(
        hostScreenPresent: Bool = false,
        hostScreenSupported: Bool = false,
        hostScreenAvailable: Bool = false,
        hostSoundSupported: Bool = false,
        hostSoundAvailable: Bool = false,
        screenGranted: Bool = false,
        screenDenyReason: String? = nil,
        hostPipeline: HostPipelineCapabilities? = nil
    ) {
        self.hostScreenPresent = hostScreenPresent
        self.hostScreenSupported = hostScreenSupported
        self.hostScreenAvailable = hostScreenAvailable
        self.hostSoundSupported = hostSoundSupported
        self.hostSoundAvailable = hostSoundAvailable
        self.screenGranted = screenGranted
        self.screenDenyReason = screenDenyReason
        self.hostPipeline = hostPipeline
    }
}

/// Local client-only picture ending (unknown app, decoder error, connection lost
/// while viewing) retained for 10 minutes or until this PC is played again.
public enum LocalPictureEnding: Equatable, Sendable {
    case couldntStart
    case couldntShowScreen
    case connectionLost
    case stoppedByAdmin
}

/// Connection reachability categories fed into the Play card status priority.
public enum PlayConnectionState: Equatable, Sendable {
    case connected
    case faltering
    case connecting
    case notConnected
    case pcBusy
    case connectionLost
    case offline
    case needsPairing
    case identityChanged
    case updateDish
    case updateSatellite
}

/// Semantic desktop Play card status in exact `play-states.md` priority order.
public enum PlayCardStatus: Equatable, Sendable {
    case stoppedResponding
    case notConnected
    case connecting
    case pcBusy
    case pcConnectionLost
    case offline
    case needsPairing
    case identityChanged
    case updateDish
    case updateSatellite
    case screenOffOnPc
    case screenNotSupported
    case screenNotAvailable
    case starting
    /// Desktop `A34`: picture is open in this Mac's Play window.
    case showingHere
    case onCast(name: String)
    case onAnotherDevice
    case couldntStart
    case couldntShowScreen
    case connectionLost
    case stopped
    case stoppedByAdmin
    case appClosed
    case ready
}

/// Semantic Play card controls and enablement (`play-states.md` §Where the picture and the sound are).
public struct PlayCardControls: Equatable, Sendable {
    public var status: PlayCardStatus
    public var tilesEnabled: Bool
    public var showSoundHere: Bool
    public var soundHereOn: Bool
    public var soundHereStruckThrough: Bool
    public var soundHereUnsupported: Bool
    public var showStop: Bool
    public var actionsDisabled: Bool
    public var selectedAppId: String?

    public init(
        status: PlayCardStatus,
        tilesEnabled: Bool,
        showSoundHere: Bool,
        soundHereOn: Bool,
        soundHereStruckThrough: Bool,
        soundHereUnsupported: Bool,
        showStop: Bool,
        actionsDisabled: Bool,
        selectedAppId: String?
    ) {
        self.status = status
        self.tilesEnabled = tilesEnabled
        self.showSoundHere = showSoundHere
        self.soundHereOn = soundHereOn
        self.soundHereStruckThrough = soundHereStruckThrough
        self.soundHereUnsupported = soundHereUnsupported
        self.showStop = showStop
        self.actionsDisabled = actionsDisabled
        self.selectedAppId = selectedAppId
    }
}

/// Tier-4 toast shown when a sound held alone on this Mac ends without asking.
public enum SoundEndedMessage: Equatable, Sendable {
    case anotherDeviceTookSound
    case couldntPlaySound
    case soundConnectionLost
    case soundStopped
}

/// User or system act mapped through "From an act to the wire".
public enum ScreenWriteAct: Equatable, Sendable {
    case playApp(appId: String)
    case showHere
    case showOnCast(targetId: String)
    case stopPicture(alsoStopSoundHere: Bool)
    case soundHereOn
    case soundWithScreen
    case soundOff
    case systemStoppedSound
    case otherPcTookDeviceSound
    case cleanOrphanedSelfViewing
}

/// Semantic D-94 / D-96 / D-103 Play pill status line (never includes `behind`).
public enum PlayPillStatus: Equatable, Sendable {
    case none
    case starting
    case stoppedResponding
    case screenNotAvailable
    case closing(appName: String)
    case stillRunning(appName: String)
    case applying
    case switching
    case soundOff
    case couldntPlaySound
}

/// Pure screen/play decision rules shared by engine and UI mappers.
public enum ScreenDecisions {

    /// True when a stream offer belongs to this client's live viewer salt.
    public static func offerMatchesViewer(_ offer: ScreenStreamOffer?, viewerTagHex: String?) -> Bool {
        guard let offer, let viewerTagHex, !viewerTagHex.isEmpty else { return false }
        return offer.viewerTag.lowercased() == viewerTagHex.lowercased()
    }

    /// True when the state says `video.on == .selfDevice` or `audio.on == .selfDevice`
    /// for a viewer this process does not hold (e.g., after an app restart).
    public static func isOrphanedSelfViewing(state: ScreenStateResponse, heldViewerTagHex: String?) -> Bool {
        let claimsSelf = state.video == .selfDevice || state.audio.on == .selfDevice
        guard claimsSelf else { return false }
        return !offerMatchesViewer(state.stream, viewerTagHex: heldViewerTagHex)
    }

    /// Sparse write to clear orphaned `self` viewing without touching another device.
    public static func orphanCleanupDelta(state: ScreenStateResponse) -> ScreenWriteDelta? {
        let clearVideo = state.video == .selfDevice
        let clearAudio = state.audio.on == .selfDevice && state.audio.route == .device
        guard clearVideo || clearAudio else { return nil }
        return ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil)
    }

    /// Map a refusal reason (from capabilities or `hostFeatures.screen`) to its status.
    public static func refusalStatus(access: ScreenAccessFacts) -> PlayCardStatus? {
        guard !access.screenGranted else { return nil }
        if !access.hostScreenPresent {
            return .updateSatellite
        }
        if !access.hostScreenSupported || access.screenDenyReason == ProtocolConstants.hostDenyNotSupported {
            return .screenNotSupported
        }
        if access.screenDenyReason == ProtocolConstants.hostDenyDisabledByHost {
            return .screenOffOnPc
        }
        return .screenNotAvailable
    }

    /// Resolve the desktop Play card status, actions, and tile enablement (`A1`–`A34`).
    public static func desktopPlayCard(
        connection: PlayConnectionState,
        access: ScreenAccessFacts,
        state: ScreenStateResponse?,
        heldViewerTagHex: String?,
        pendingTilePress: Bool,
        localEnding: LocalPictureEnding?
    ) -> PlayCardControls {
        if let unreachable = unreachableCardControls(
            connection: connection,
            state: state,
            access: access,
            heldViewerTagHex: heldViewerTagHex,
            pendingTilePress: pendingTilePress
        ) {
            return unreachable
        }
        if let refusal = refusalStatus(access: access) {
            return disabledOrPendingCard(status: refusal, tilesEnabled: false)
        }
        let state = state ?? ScreenStateResponse()
        let orphaned = isOrphanedSelfViewing(state: state, heldViewerTagHex: heldViewerTagHex)
        let effectiveVideo: ScreenVideoPlace = (orphaned && state.video == .selfDevice) ? .none : state.video
        let effectiveAudioOn: ScreenAudioPlace = (orphaned && state.audio.on == .selfDevice) ? .none : state.audio.on
        let status = connectedStatus(
            state: state,
            effectiveVideo: effectiveVideo,
            pendingTilePress: pendingTilePress,
            localEnding: localEnding
        )
        let actions = desktopActions(
            effectiveVideo: effectiveVideo,
            effectiveAudioOn: effectiveAudioOn,
            audioRoute: state.audio.route,
            hostSoundSupported: access.hostSoundSupported
        )
        return PlayCardControls(
            status: status,
            tilesEnabled: true,
            showSoundHere: actions.showSoundHere,
            soundHereOn: actions.soundHereOn,
            soundHereStruckThrough: actions.soundHereStruckThrough,
            soundHereUnsupported: actions.soundHereUnsupported,
            showStop: actions.showStop,
            actionsDisabled: false,
            selectedAppId: effectiveVideo == .none ? nil : state.app?.id
        )
    }

    /// Map a sound ending reason to its tier-4 toast message.
    public static func soundEndedMessage(reason: ScreenEndReason) -> SoundEndedMessage {
        switch reason {
        case .takenOver: .anotherDeviceTookSound
        case .captureFailed, .encoderFailed, .viewerFailed: .couldntPlaySound
        case .viewerLost, .sessionClosed: .soundConnectionLost
        case .appExited, .launchFailed, .closed, .stopped, .disabledByHost, .shutdown, .restarted, .adminStopped:
            .soundStopped
        }
    }

    /// Build the exact sparse `POST /api/screen` write delta per "From an act to the wire".
    public static func writeDelta(
        for act: ScreenWriteAct,
        currentState: ScreenStateResponse?,
        viewer: ScreenViewerDescriptor?,
        keepStreamId: UInt32?,
        quickSettings: StreamQuickSettingsWire? = nil,
        sessionMode: String? = nil
    ) -> ScreenWriteDelta {
        let appWhenNone: String? = currentState?.app == nil ? "desktop" : nil
        let currentVideo = currentState?.video ?? ScreenVideoPlace.none
        let videoIsNowhere = currentVideo == ScreenVideoPlace.none
        let unmuteIfNone: String? = currentState?.audio.route == .off ? "picture" : nil
        switch act {
        case let .playApp(appId):
            return ScreenWriteDelta(
                app: appId,
                video: videoIsNowhere ? "self" : nil,
                audio: videoIsNowhere ? unmuteIfNone : nil,
                keep: videoIsNowhere ? keepStreamId : nil,
                viewer: videoIsNowhere ? viewer : nil,
                sessionMode: sessionMode,
                quickSettings: quickSettings
            )
        case .showHere:
            return ScreenWriteDelta(
                app: appWhenNone,
                video: "self",
                audio: unmuteIfNone,
                keep: keepStreamId,
                viewer: viewer,
                sessionMode: sessionMode,
                quickSettings: quickSettings
            )
        case let .showOnCast(targetId):
            return ScreenWriteDelta(app: appWhenNone, video: targetId)
        case let .stopPicture(alsoStopSoundHere):
            return ScreenWriteDelta(video: "none", audio: alsoStopSoundHere ? "none" : nil)
        case .soundHereOn:
            return ScreenWriteDelta(app: appWhenNone, audio: "self", keep: keepStreamId, viewer: viewer)
        case .soundWithScreen:
            return ScreenWriteDelta(audio: "picture")
        case .soundOff, .systemStoppedSound, .otherPcTookDeviceSound:
            return ScreenWriteDelta(audio: "none")
        case .cleanOrphanedSelfViewing:
            return currentState.flatMap(orphanCleanupDelta) ?? ScreenWriteDelta()
        }
    }

    /// D-96 / D-103 transient status banner priority (zero chrome at rest when `.none`).
    public static func playPillStatus(
        isStarting: Bool,
        isStoppedResponding: Bool,
        isCaptureBlocked: Bool,
        closingAppName: String?,
        stillRunningAppName: String?,
        soundOff: Bool,
        couldntPlaySound: Bool,
        hasFirstPicture: Bool = true,
        liveReconfigureState: StreamLiveReconfigureState = .idle
    ) -> PlayPillStatus {
        if !hasFirstPicture || isStarting {
            return .starting
        }
        if isStoppedResponding {
            return .stoppedResponding
        }
        if isCaptureBlocked {
            return .screenNotAvailable
        }
        if let closingAppName {
            return .closing(appName: closingAppName)
        }
        if let stillRunningAppName {
            return .stillRunning(appName: stillRunningAppName)
        }
        if liveReconfigureState == .applying {
            return .applying
        }
        if liveReconfigureState == .switching {
            return .switching
        }
        if couldntPlaySound {
            return .couldntPlaySound
        }
        if soundOff {
            return .soundOff
        }
        return .none
    }

    /// D-94 Play pill stays visible whenever any status, open menu, hover,
    /// keyboard focus, or VoiceOver requires it.
    public static func shouldKeepPlayPillVisible(
        status: PlayPillStatus,
        menuOpen: Bool,
        hovered: Bool,
        keyboardFocused: Bool,
        voiceOverEnabled: Bool
    ) -> Bool {
        status != .none || menuOpen || hovered || keyboardFocused || voiceOverEnabled
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Play-card status, action, and write-delta helpers for `ScreenDecisions`.
extension ScreenDecisions {

    static func unreachableCardControls(
        connection: PlayConnectionState,
        state: ScreenStateResponse?,
        access: ScreenAccessFacts,
        heldViewerTagHex: String?,
        pendingTilePress: Bool
    ) -> PlayCardControls? {
        switch connection {
        case .connected: nil
        case .faltering:
            falteringCardControls(state: state, access: access, heldViewerTagHex: heldViewerTagHex)
        case .notConnected: disabledOrPendingCard(status: pendingTilePress ? .starting : .notConnected, tilesEnabled: true)
        case .connecting: disabledOrPendingCard(status: pendingTilePress ? .starting : .connecting, tilesEnabled: true)
        case .pcBusy: disabledOrPendingCard(status: .pcBusy, tilesEnabled: false)
        case .connectionLost: disabledOrPendingCard(status: .pcConnectionLost, tilesEnabled: false)
        case .offline: disabledOrPendingCard(status: .offline, tilesEnabled: false)
        case .needsPairing: disabledOrPendingCard(status: .needsPairing, tilesEnabled: false)
        case .identityChanged: disabledOrPendingCard(status: .identityChanged, tilesEnabled: false)
        case .updateDish: disabledOrPendingCard(status: .updateDish, tilesEnabled: false)
        case .updateSatellite: disabledOrPendingCard(status: .updateSatellite, tilesEnabled: false)
        }
    }

    private static func falteringCardControls(
        state: ScreenStateResponse?,
        access: ScreenAccessFacts,
        heldViewerTagHex: String?
    ) -> PlayCardControls {
        let state = state ?? ScreenStateResponse()
        let orphaned = isOrphanedSelfViewing(state: state, heldViewerTagHex: heldViewerTagHex)
        let effectiveVideo: ScreenVideoPlace = (orphaned && state.video == .selfDevice) ? .none : state.video
        let effectiveAudioOn: ScreenAudioPlace = (orphaned && state.audio.on == .selfDevice) ? .none : state.audio.on
        let actions = desktopActions(
            effectiveVideo: effectiveVideo,
            effectiveAudioOn: effectiveAudioOn,
            audioRoute: state.audio.route,
            hostSoundSupported: access.hostSoundSupported
        )
        return PlayCardControls(
            status: .stoppedResponding,
            tilesEnabled: false,
            showSoundHere: actions.showSoundHere,
            soundHereOn: actions.soundHereOn,
            soundHereStruckThrough: actions.soundHereStruckThrough,
            soundHereUnsupported: actions.soundHereUnsupported,
            showStop: actions.showStop,
            actionsDisabled: true,
            selectedAppId: effectiveVideo == .none ? nil : state.app?.id
        )
    }

    static func disabledOrPendingCard(status: PlayCardStatus, tilesEnabled: Bool) -> PlayCardControls {
        PlayCardControls(
            status: status,
            tilesEnabled: tilesEnabled,
            showSoundHere: false,
            soundHereOn: false,
            soundHereStruckThrough: false,
            soundHereUnsupported: false,
            showStop: false,
            actionsDisabled: true,
            selectedAppId: nil
        )
    }

    static func connectedStatus(
        state: ScreenStateResponse,
        effectiveVideo: ScreenVideoPlace,
        pendingTilePress: Bool,
        localEnding: LocalPictureEnding?
    ) -> PlayCardStatus {
        if pendingTilePress || state.app?.state == .starting {
            return .starting
        }
        switch effectiveVideo {
        case .selfDevice: return .showingHere
        case let .cast(_, name, _): return .onCast(name: name)
        case .other: return .onAnotherDevice
        case .none:
            if let localEnding {
                return statusForLocalEnding(localEnding)
            }
            if let ended = state.ended, ended.what == .picture {
                return statusForPictureEnding(ended.reason)
            }
            return .ready
        }
    }

    private static func statusForLocalEnding(_ ending: LocalPictureEnding) -> PlayCardStatus {
        switch ending {
        case .couldntStart: .couldntStart
        case .couldntShowScreen: .couldntShowScreen
        case .connectionLost: .connectionLost
        case .stoppedByAdmin: .stoppedByAdmin
        }
    }

    static func statusForPictureEnding(_ reason: ScreenEndReason) -> PlayCardStatus {
        switch reason {
        case .appExited, .closed: .appClosed
        case .launchFailed: .couldntStart
        case .captureFailed, .encoderFailed, .viewerFailed: .couldntShowScreen
        case .viewerLost, .sessionClosed: .connectionLost
        case .stopped, .disabledByHost: .stopped
        case .adminStopped: .stoppedByAdmin
        case .takenOver, .restarted, .shutdown: .ready
        }
    }

    struct DesktopActionFlags {
        var showSoundHere: Bool
        var soundHereOn: Bool
        var soundHereStruckThrough: Bool
        var soundHereUnsupported: Bool
        var showStop: Bool
    }

    static func desktopActions(
        effectiveVideo: ScreenVideoPlace,
        effectiveAudioOn: ScreenAudioPlace,
        audioRoute: ScreenAudioRoute?,
        hostSoundSupported: Bool
    ) -> DesktopActionFlags {
        let soundUnsupported = !hostSoundSupported
        let soundIsOff = audioRoute == .off && effectiveVideo != .none
        switch effectiveVideo {
        case .none:
            let soundHereAlone = effectiveAudioOn == .selfDevice && audioRoute == .device
            return DesktopActionFlags(
                showSoundHere: soundHereAlone,
                soundHereOn: soundHereAlone,
                soundHereStruckThrough: false,
                soundHereUnsupported: false,
                showStop: false
            )
        case .selfDevice:
            let soundWithPictureHere = effectiveAudioOn == .selfDevice && audioRoute == .picture
            return DesktopActionFlags(
                showSoundHere: !soundWithPictureHere,
                soundHereOn: false,
                soundHereStruckThrough: soundIsOff && !soundUnsupported,
                soundHereUnsupported: !soundWithPictureHere && soundUnsupported,
                showStop: true
            )
        case .other:
            let soundHereOn = effectiveAudioOn == .selfDevice && audioRoute == .device
            return DesktopActionFlags(
                showSoundHere: true,
                soundHereOn: soundHereOn,
                soundHereStruckThrough: !soundHereOn && soundIsOff && !soundUnsupported,
                soundHereUnsupported: !soundHereOn && soundUnsupported,
                showStop: false
            )
        case .cast:
            let soundHereOn = effectiveAudioOn == .selfDevice && audioRoute == .device
            return DesktopActionFlags(
                showSoundHere: true,
                soundHereOn: soundHereOn,
                soundHereStruckThrough: !soundHereOn && soundIsOff && !soundUnsupported,
                soundHereUnsupported: !soundHereOn && soundUnsupported,
                showStop: true
            )
        }
    }
}

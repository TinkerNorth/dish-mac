// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

struct PcDetailCloseAppConfirmation: Equatable {
    let appId: String
    let appName: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

func closeAppDialogTitle(_ confirm: PcDetailCloseAppConfirmation?) -> String {
    confirm?.title ?? ""
}

struct PcDetailAppRowState: Equatable, Identifiable {
    let id: String
    let name: String
    let symbolName: String
    let statusText: String?
    let isSelected: Bool
    let rowFill: Color
    let titleTone: Color
    let canPlay: Bool
    let playLabel: String
    let canClose: Bool
    let closeLabel: String
    let closeConfirm: PcDetailCloseAppConfirmation
}

enum PcDetailShowOnChoice: Equatable {
    case off
    case thisMac
    case cast(id: String, name: String)
    case onAnotherDevice
}

struct PcDetailShowOnState: Equatable {
    let label: String
    let currentValueText: String
    let currentChoice: PcDetailShowOnChoice
    let offLabel: String
    let thisMacLabel: String
    let onAnotherDeviceLabel: String
    let targets: [ScreenTarget]
    let targetsStatusText: String?
}

enum PcDetailSoundChoice: Equatable {
    case withScreen
    case thisMac
    case off
    case onAnotherDevice
}

struct PcDetailSoundState: Equatable {
    let label: String
    let isSupported: Bool
    let unsupportedText: String
    let unsupportedHint: String
    let currentChoice: PcDetailSoundChoice
    let currentValueText: String
    let withScreenLabel: String
    let thisMacLabel: String
    let offLabel: String
    let onAnotherDeviceLabel: String
    let showsWithScreen: Bool
    let showsThisMac: Bool
    let showsOff: Bool
}

struct PcDetailScreenState: Equatable {
    let sectionTitle: String
    let screenRowLabel: String
    let screenRowValue: String
    let screenRowTone: Color
    let screenRowSubline: String?
    let screenRowHint: String?
    let appsLabel: String
    let apps: [PcDetailAppRowState]
    let showOn: PcDetailShowOnState?
    let sound: PcDetailSoundState?
    let hostPipeline: PcDetailHostPipelineState?
    let pictureLabel: String
    let showsPictureRow: Bool
}

func pcDetailScreenState(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    remembered: RememberedScreenGrant?,
    isPlayWindowOpen: Bool,
    heldViewerTagHex: String?,
    words: L10n = .app
) -> PcDetailScreenState? {
    guard summary.kind == .satellite, summary.live != .found else { return nil }
    let access = snapshot?.access ?? ScreenAccessFacts()
    let state = snapshot?.state
    let row = screenAccessRow(
        summary: summary,
        snapshot: snapshot,
        isPlayWindowOpen: isPlayWindowOpen,
        heldViewerTagHex: heldViewerTagHex,
        words: words
    )
    let grantedEver = access.screenGranted || remembered?.granted == true
    let apps = grantedEver
        ? detailAppRows(
            summary: summary,
            snapshot: snapshot,
            remembered: remembered,
            isPlayWindowOpen: isPlayWindowOpen,
            heldViewerTagHex: heldViewerTagHex,
            words: words
        )
        : []
    let liveGranted = summary.live == .connected && access.screenGranted
    return PcDetailScreenState(
        sectionTitle: words.screenAndSound,
        screenRowLabel: words.screenLabel,
        screenRowValue: row.value,
        screenRowTone: row.tone,
        screenRowSubline: row.subline,
        screenRowHint: row.hint,
        appsLabel: words.appsLabel,
        apps: apps,
        showOn: liveGranted
            ? detailShowOnState(state: state, snapshot: snapshot, isPlayWindowOpen: isPlayWindowOpen, words: words)
            : nil,
        sound: liveGranted
            ? detailSoundState(access: access, state: state, isPlayWindowOpen: isPlayWindowOpen, words: words)
            : nil,
        hostPipeline: liveGranted ? detailHostPipelineState(access: access, state: state, words: words) : nil,
        pictureLabel: words.pictureLabel,
        showsPictureRow: liveGranted && isPlayWindowOpen
    )
}

/// Muted note beside Disconnect when picture is on a Cast TV (`detail-screens.md`).
func pcDetailCastDisconnectNote(snapshot: PcScreenSnapshot?, words: L10n = .app) -> String? {
    guard case let .cast(_, tvName, _) = snapshot?.state?.video else { return nil }
    return words.theScreenStaysOn(tvName)
}

/// Extra Forget confirmation sentence when Dish sent the picture to a Cast TV (D-91).
func pcDetailCastForgetSuffix(snapshot: PcScreenSnapshot?, words: L10n = .app) -> String? {
    guard case let .cast(_, tvName, .selfDevice) = snapshot?.state?.video else { return nil }
    return words.alsoStopsTheScreenOn(tvName)
}

/// Mono tabular picture telemetry text for `PcDetailPictureLeaf` and `PlayPillView`.
func screenPictureFiguresText(_ telemetry: ScreenMediaTelemetry, words: L10n = .app) -> String? {
    guard telemetry.width > 0, telemetry.height > 0 else { return nil }
    if let latencyMs = telemetry.latencyMs, latencyMs > 0 {
        return words.pictureFiguresWithLatency(telemetry.width, telemetry.height, telemetry.fps, latencyMs)
    }
    return words.pictureFigures(telemetry.width, telemetry.height, telemetry.fps)
}

private struct ScreenAccessRow {
    let value: String
    let tone: Color
    let subline: String?
    let hint: String?
}

private func screenAccessRow(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    isPlayWindowOpen: Bool,
    heldViewerTagHex: String?,
    words: L10n
) -> ScreenAccessRow {
    if summary.settledProtocolVersion > 0, !ProtocolConstants.settledSpeaksV6(summary.settledProtocolVersion) {
        return ScreenAccessRow(value: words.needsSatelliteVOrLater("2.6"), tone: DishTheme.muted, subline: nil, hint: nil)
    }
    let access = snapshot?.access ?? ScreenAccessFacts()
    if access.screenGranted {
        let subline = detailStatusSubline(
            summary: summary,
            snapshot: snapshot,
            isPlayWindowOpen: isPlayWindowOpen,
            heldViewerTagHex: heldViewerTagHex,
            words: words
        )
        return ScreenAccessRow(value: words.allowed, tone: DishTheme.success, subline: subline, hint: nil)
    }
    if access.hostScreenPresent, !access.hostScreenSupported {
        return ScreenAccessRow(
            value: words.screenNotSupported,
            tone: DishTheme.muted,
            subline: nil,
            hint: words.openSettingsInSatelliteHint
        )
    }
    return deniedScreenRow(reason: access.screenDenyReason, words: words)
}

private func deniedScreenRow(reason: String?, words: L10n) -> ScreenAccessRow {
    switch reason {
    case ProtocolConstants.hostDenyDisabledByHost:
        ScreenAccessRow(value: words.screenOffOnThePc, tone: DishTheme.warning, subline: nil, hint: words.turnOnAllowScreenAndSoundHint)
    case ProtocolConstants.hostDenyNotSupported:
        ScreenAccessRow(value: words.screenNotSupported, tone: DishTheme.muted, subline: nil, hint: words.openSettingsInSatelliteHint)
    case nil:
        ScreenAccessRow(value: words.notAvailable, tone: DishTheme.muted, subline: nil, hint: nil)
    default:
        ScreenAccessRow(value: words.screenNotAvailable, tone: DishTheme.warning, subline: nil, hint: words.openSettingsInSatelliteHint)
    }
}

private func detailStatusSubline(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    isPlayWindowOpen _: Bool,
    heldViewerTagHex: String?,
    words: L10n
) -> String? {
    let controls = ScreenDecisions.desktopPlayCard(
        connection: playConnectionState(summary),
        access: snapshot?.access ?? ScreenAccessFacts(
            hostScreenPresent: true,
            hostScreenSupported: true,
            hostScreenAvailable: true,
            hostSoundSupported: true,
            hostSoundAvailable: true,
            screenGranted: true
        ),
        state: snapshot?.state,
        heldViewerTagHex: heldViewerTagHex,
        pendingTilePress: snapshot?.pendingTileAppId != nil,
        localEnding: snapshot?.localEnding
    )
    switch controls.status {
    case .ready: return nil
    case .showingHere: return words.showingHere
    case let .onCast(tvName): return words.onTarget(tvName)
    case .onAnotherDevice: return words.onAnotherDevice
    case .starting: return words.startingEllipsis
    case .stoppedResponding: return words.stoppedResponding
    case .notConnected: return words.notConnected
    case .connecting: return words.connecting
    case .couldntStart: return words.couldntStart
    case .couldntShowScreen: return words.couldntShowTheScreen
    case .connectionLost: return words.connectionLost
    case .stopped: return words.stopped
    case .appClosed: return words.appClosed
    case .screenOffOnPc: return words.screenOffOnThePc
    case .screenNotSupported: return words.screenNotSupported
    case .screenNotAvailable: return words.screenNotAvailable
    case .pcBusy, .pcConnectionLost, .offline, .needsPairing, .identityChanged, .updateDish, .updateSatellite:
        return nil
    }
}

private func detailAppRows(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    remembered: RememberedScreenGrant?,
    isPlayWindowOpen: Bool,
    heldViewerTagHex: String?,
    words: L10n
) -> [PcDetailAppRowState] {
    let state = snapshot?.state
    let sourceApps = detailSourceApps(state: state, remembered: remembered, words: words)
    let isConnected = summary.live == .connected && (snapshot?.access.screenGranted == true)
    let canPlay = isConnected || summary.live == .ready
        || (summary.live == .connecting && !summary.isRetrying)
        || (summary.live == .saved && summary.lastCloseReason == .replaced)
    let video = state?.video ?? ScreenVideoPlace.none
    let isOrphan = state.map { ScreenDecisions.isOrphanedSelfViewing(state: $0, heldViewerTagHex: heldViewerTagHex) } ?? false
    let showingAnywhere = !isOrphan && video != ScreenVideoPlace.none && (video != .selfDevice || isPlayWindowOpen)
    let selectedId = showingAnywhere ? state?.app?.id : nil
    return sourceApps.map { app in
        detailAppRow(
            app,
            selectedId: selectedId,
            closingAppId: snapshot?.closingAppId,
            isConnected: isConnected,
            canPlay: canPlay,
            words: words
        )
    }
}

private func detailSourceApps(state: ScreenStateResponse?, remembered: RememberedScreenGrant?, words: L10n) -> [ScreenApp] {
    if let live = state?.apps, !live.isEmpty {
        return live
    }
    if let saved = remembered?.apps, !saved.isEmpty {
        return saved
    }
    return [ScreenApp(id: "desktop", kind: .desktop, name: words.desktopApp, running: false, closing: false)]
}

private func detailAppRow(
    _ app: ScreenApp,
    selectedId: String?,
    closingAppId: String?,
    isConnected: Bool,
    canPlay: Bool,
    words: L10n
) -> PcDetailAppRowState {
    let displayName = app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
    let isSelected = selectedId == app.id
    let isClosing = app.closing || closingAppId == app.id
    let showRunning = isConnected && app.running && app.kind != .desktop
    let statusText: String? = isClosing ? words.closingEllipsis : (showRunning ? words.running : nil)
    let closeMessage = isSelected
        ? paragraph(words.closeAppMessage, words.closeCurrentAppStopsPicture)
        : words.closeAppMessage
    return PcDetailAppRowState(
        id: app.id,
        name: displayName,
        symbolName: playAppSymbolName(app.kind),
        statusText: statusText,
        isSelected: isSelected,
        rowFill: isSelected ? DishTheme.primaryFill : DishTheme.surfaceDim,
        titleTone: isSelected ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        canPlay: canPlay,
        playLabel: words.play,
        canClose: showRunning && !isClosing,
        closeLabel: words.close,
        closeConfirm: PcDetailCloseAppConfirmation(
            appId: app.id,
            appName: displayName,
            title: words.closeAppTitle(displayName),
            message: closeMessage,
            confirm: words.closeApp,
            cancel: words.cancel
        )
    )
}

private func detailShowOnState(
    state: ScreenStateResponse?,
    snapshot: PcScreenSnapshot?,
    isPlayWindowOpen: Bool,
    words: L10n
) -> PcDetailShowOnState {
    let choice: PcDetailShowOnChoice
    let currentText: String
    switch state?.video ?? ScreenVideoPlace.none {
    case .none:
        choice = .off
        currentText = words.off
    case .selfDevice:
        if isPlayWindowOpen {
            choice = .thisMac
            currentText = words.thisMac
        } else {
            choice = .off
            currentText = words.off
        }
    case let .cast(target, name, _):
        choice = .cast(id: target, name: name)
        currentText = name
    case .other:
        choice = .onAnotherDevice
        currentText = words.onAnotherDevice
    }
    let targets = snapshot?.targets ?? []
    let searching = snapshot?.targetsSearching ?? false
    let targetsStatus: String? = searching ? words.lookingForTvs : (targets.isEmpty ? words.noTvsFound : nil)
    return PcDetailShowOnState(
        label: words.showOn,
        currentValueText: currentText,
        currentChoice: choice,
        offLabel: words.off,
        thisMacLabel: words.thisMac,
        onAnotherDeviceLabel: words.onAnotherDevice,
        targets: targets,
        targetsStatusText: targetsStatus
    )
}

private func detailSoundState(
    access: ScreenAccessFacts,
    state: ScreenStateResponse?,
    isPlayWindowOpen: Bool,
    words: L10n
) -> PcDetailSoundState {
    let video = state?.video ?? ScreenVideoPlace.none
    let showingHere = video == .selfDevice && isPlayWindowOpen
    let showingAnywhere = video != ScreenVideoPlace.none && (video != .selfDevice || isPlayWindowOpen)
    let route = state?.audio.route
    let on = state?.audio.on ?? .none
    let choice: PcDetailSoundChoice
    let currentText: String
    switch (route, on) {
    case (.off, _):
        choice = .off
        currentText = words.off
    case (.device, .selfDevice):
        choice = .thisMac
        currentText = words.thisMac
    case (.device, .other):
        choice = .onAnotherDevice
        currentText = words.onAnotherDevice
    default:
        choice = .withScreen
        currentText = words.withTheScreen
    }
    return PcDetailSoundState(
        label: words.soundLabel,
        isSupported: access.hostSoundSupported,
        unsupportedText: words.soundNotSupported,
        unsupportedHint: words.openSettingsInSatelliteHint,
        currentChoice: choice,
        currentValueText: currentText,
        withScreenLabel: words.withTheScreen,
        thisMacLabel: words.thisMac,
        offLabel: words.off,
        onAnotherDeviceLabel: words.onAnotherDevice,
        showsWithScreen: true,
        showsThisMac: !showingHere,
        showsOff: showingAnywhere || on == .selfDevice
    )
}

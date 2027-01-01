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
    let coverRequest: AppArtworkRequest?
    let statusText: String?
    let isSelected: Bool
    let rowFill: Color
    let titleTone: Color
    let canPlay: Bool
    let playLabel: String
    let canClose: Bool
    let closeLabel: String
    let closeConfirm: PcDetailCloseAppConfirmation
    let canForceClose: Bool
    let forceCloseLabel: String
    let forceCloseConfirm: PcDetailCloseAppConfirmation?
}

struct PcDetailActiveStreamRow: Equatable, Identifiable {
    let id: UInt32
    let deviceName: String
    let detailLine: String
    let policyLabel: String
    let policyTone: Color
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
    let allAppsTitle: String
    let apps: [PcDetailAppRowState]
    let activeStreamsTitle: String
    let activeStreams: [PcDetailActiveStreamRow]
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
    guard summary.kind == .satellite, summary.record != .none else { return nil }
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
        allAppsTitle: words.allApps,
        apps: apps,
        activeStreamsTitle: words.activeStreamsSection,
        activeStreams: detailActiveStreamRows(state: state, words: words),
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
    case .stoppedByAdmin: return words.stoppedOnPc(connectionTitle(summary))
    case .appClosed: return words.appClosed
    case .screenOffOnPc: return words.screenOffOnThePc
    case .screenNotSupported: return words.screenNotSupported
    case .screenNotAvailable: return words.screenNotAvailable
    case .pcBusy, .pcConnectionLost, .offline, .needsPairing, .identityChanged, .updateDish, .updateSatellite:
        return nil
    }
}

private struct DetailAppRowContext {
    let connectionId: String
    let selectedId: String?
    let activeHostAppId: String?
    let closingAppId: String?
    let stillRunningAppId: String?
    let isConnected: Bool
    let canPlay: Bool
    let activeViewerCount: Int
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
    let isConnected = summary.live == .connected && snapshot?.access.screenGranted == true
    let canPlay = canPlayDetailSummary(summary, isConnected: isConnected)
    let selectedId = selectedDetailAppId(state: state, isPlayWindowOpen: isPlayWindowOpen, heldViewerTagHex: heldViewerTagHex)
    let viewerCount = max(
        1,
        state?.multiStream?.activeViewerCount ?? 0,
        state?.multiStream?.activeStreamCount ?? 0,
        state?.streams.count ?? 0
    )
    let context = DetailAppRowContext(
        connectionId: summary.id,
        selectedId: selectedId,
        activeHostAppId: state?.app?.id,
        closingAppId: snapshot?.closingAppId,
        stillRunningAppId: snapshot?.stillRunningAppId,
        isConnected: isConnected,
        canPlay: canPlay,
        activeViewerCount: viewerCount
    )
    return sourceApps.map { detailAppRow($0, context: context, words: words) }
}

private func canPlayDetailSummary(_ summary: ConnectionSummary, isConnected: Bool) -> Bool {
    if isConnected || summary.live == .ready {
        return true
    }
    if summary.live == .connecting, !summary.isRetrying {
        return true
    }
    return summary.live == .saved && summary.lastCloseReason == .replaced
}

private func selectedDetailAppId(
    state: ScreenStateResponse?,
    isPlayWindowOpen: Bool,
    heldViewerTagHex: String?
) -> String? {
    guard let state else { return nil }
    let isOrphan = ScreenDecisions.isOrphanedSelfViewing(state: state, heldViewerTagHex: heldViewerTagHex)
    guard !isOrphan, state.video != ScreenVideoPlace.none, state.video != .selfDevice || isPlayWindowOpen else { return nil }
    return state.app?.id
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
    context: DetailAppRowContext,
    words: L10n
) -> PcDetailAppRowState {
    let displayName = detailAppDisplayName(app, words: words)
    let isSelected = context.selectedId == app.id
    let isClosing = app.closing || context.closingAppId == app.id
    let showRunning = context.isConnected && app.running && app.kind != .desktop
    let forceConfirm = makeForceCloseConfirm(app: app, name: displayName, stillRunningAppId: context.stillRunningAppId, words: words)
    return PcDetailAppRowState(
        id: app.id,
        name: displayName,
        symbolName: playAppSymbolName(app.kind),
        coverRequest: detailAppCoverRequest(app, connectionId: context.connectionId),
        statusText: detailAppStatusText(isClosing: isClosing, showRunning: showRunning, words: words),
        isSelected: isSelected,
        rowFill: isSelected ? DishTheme.primaryFill : DishTheme.surfaceDim,
        titleTone: isSelected ? DishTheme.onPrimaryFill : DishTheme.onSurface,
        canPlay: context.canPlay,
        playLabel: isSelected ? words.multiStreamReturnToStream : words.play,
        canClose: showRunning && !isClosing && forceConfirm == nil,
        closeLabel: words.close,
        closeConfirm: makeCloseAppConfirm(
            app: app,
            name: displayName,
            isSelected: isSelected,
            isActiveHostApp: context.activeHostAppId == app.id,
            activeViewerCount: context.activeViewerCount,
            words: words
        ),
        canForceClose: forceConfirm != nil,
        forceCloseLabel: words.forceClose,
        forceCloseConfirm: forceConfirm
    )
}

private func detailAppDisplayName(_ app: ScreenApp, words: L10n) -> String {
    app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
}

private func detailAppStatusText(isClosing: Bool, showRunning: Bool, words: L10n) -> String? {
    if isClosing {
        return words.closingEllipsis
    }
    return showRunning ? words.running : nil
}

private func detailAppCoverRequest(_ app: ScreenApp, connectionId: String) -> AppArtworkRequest? {
    guard app.hasArt(for: .cover) else { return nil }
    return AppArtworkRequest(connectionId: connectionId, appId: app.id, variant: .cover, etag: app.etag(for: .cover), maxPixelSize: 80)
}

private func makeCloseAppConfirm(
    app: ScreenApp,
    name: String,
    isSelected: Bool,
    isActiveHostApp: Bool,
    activeViewerCount: Int,
    words: L10n
) -> PcDetailCloseAppConfirmation {
    let message: String = if isSelected || isActiveHostApp, activeViewerCount > 1 {
        words.closeAppForAllViewersMessage(name, activeViewerCount)
    } else if isSelected {
        paragraph(words.closeAppMessage, words.closeCurrentAppStopsPicture)
    } else {
        words.closeAppMessage
    }
    return PcDetailCloseAppConfirmation(
        appId: app.id,
        appName: name,
        title: words.closeAppTitle(name),
        message: message,
        confirm: words.closeApp,
        cancel: words.cancel
    )
}

private func detailActiveStreamRows(state: ScreenStateResponse?, words: L10n) -> [PcDetailActiveStreamRow] {
    guard let streams = state?.streams, !streams.isEmpty else { return [] }
    return streams.map { stream in
        let display = stream.displayName.isEmpty
            ? (stream.isVirtualDisplay ? words.virtualDisplay : words.physicalMonitor)
            : stream.displayName
        var parts = [display]
        if stream.width > 0, stream.height > 0, stream.fps > 0 {
            parts.append("\(stream.width)×\(stream.height) \(stream.fps) fps")
        }
        return PcDetailActiveStreamRow(
            id: stream.id,
            deviceName: stream.deviceName.isEmpty ? stream.deviceId : stream.deviceName,
            detailLine: parts.joined(separator: " · "),
            policyLabel: inputPolicyLabel(stream.inputMode, words: words),
            policyTone: inputPolicyTone(stream.inputMode)
        )
    }
}

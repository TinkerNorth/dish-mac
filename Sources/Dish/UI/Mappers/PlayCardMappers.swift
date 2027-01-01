// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Pure model for one 340 pt Mac Play card (`A1`–`A34`, D-91, D-94, D-109).
struct HomePlayCardModel: Identifiable, Equatable {
    let id: String
    let name: String
    let statusSummary: String
    let copyableText: String
    let visual: PlayCardVisual
    let commandSpec: PlayCardCommandSpec
    let soundHereIsOn: Bool
    let stopAlsoStopsSoundAlone: Bool
    let destinationAccessory: PlayCardDestinationAccessory?
}

/// Builds the ordered Home Play cards for every Satellite PC whose last answer
/// granted its screen AND every paired Moonlight / Sunshine / Apollo / Vibepollo /
/// Wolf / Punktfunk PC (D-91, D-98, D-101).
func homePlayCards(
    connections: [ConnectionSummary],
    snapshots: [String: PcScreenSnapshot],
    rememberedGrants: [String: RememberedScreenGrant],
    sessionVisiblePlayIds: Set<String> = [],
    playWindowOpenConnectionId: String?,
    heldViewerTagHex: String?,
    pairingInFlight: Set<String> = [],
    moonlightApps: [String: [MoonlightApp]] = [:],
    wakingConnectionIds: Set<String> = [],
    wakeStillWaitingConnectionIds: Set<String> = [],
    wakeFailedConnectionIds: Set<String> = [],
    selectedPlayDestinations: [String: String] = [:],
    words: L10n = .app
) -> [HomePlayCardModel] {
    connections.compactMap { summary in
        guard summary.record != .none else { return nil }
        let options = PlayCardBuildOptions(
            isPlayWindowOpen: playWindowOpenConnectionId == summary.id,
            pairingInFlight: pairingInFlight.contains(summary.id),
            isWaking: wakingConnectionIds.contains(summary.id),
            wakeStillWaiting: wakeStillWaitingConnectionIds.contains(summary.id),
            wakeFailed: wakeFailedConnectionIds.contains(summary.id),
            selectedDestinationId: selectedPlayDestinations[summary.id]
        )
        if summary.kind == .moonlight {
            guard summary.record == .paired else { return nil }
            return buildMoonlightPlayCard(
                summary: summary,
                apps: moonlightApps[summary.id] ?? [],
                options: options,
                words: words
            )
        }
        guard summary.kind == .satellite else { return nil }
        let snap = snapshots[summary.id]
        let remembered = rememberedGrants[summary.id]
        let grantedEver = snap?.access.screenGranted == true
            || remembered?.granted == true
            || sessionVisiblePlayIds.contains(summary.id)
        guard grantedEver else { return nil }
        return buildPlayCard(
            summary: summary,
            snapshot: snap,
            remembered: remembered,
            heldViewerTagHex: heldViewerTagHex,
            options: options,
            words: words
        )
    }
}

func playConnectionState(_ summary: ConnectionSummary, pairingInFlight: Bool = false) -> PlayConnectionState {
    if summary.identityChanged {
        return .identityChanged
    }
    if summary.pcBusy {
        return .pcBusy
    }
    if summary.compat == .dishUpdateRequired {
        return .updateDish
    }
    if summary.compat == .satelliteUpdateRequired {
        return .updateSatellite
    }
    if pairingInFlight {
        return .needsPairing
    }
    switch summary.live {
    case .connected: return .connected
    case .unstable: return .faltering
    case .ready: return .notConnected
    case .connecting: return summary.isRetrying ? .connectionLost : .connecting
    case .saved: return summary.lastCloseReason == .replaced ? .notConnected : .offline
    case .found, .stale: return .needsPairing
    }
}

private func buildPlayCard(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    remembered: RememberedScreenGrant?,
    heldViewerTagHex: String?,
    options: PlayCardBuildOptions,
    words: L10n
) -> HomePlayCardModel {
    let name = connectionTitle(summary)
    let access = snapshot?.access ?? defaultGrantedScreenAccess()
    let connState = playConnectionState(summary, pairingInFlight: options.pairingInFlight)
    let controls = ScreenDecisions.desktopPlayCard(
        connection: connState,
        access: access,
        state: snapshot?.state,
        heldViewerTagHex: heldViewerTagHex,
        pendingTilePress: snapshot?.pendingTileAppId != nil,
        localEnding: snapshot?.localEnding
    )
    let mapped = mapPlayStatus(status: controls.status, summary: summary, options: options, words: words)
    let canWakeAndPlay = controls.status == .offline && summary.record == .paired && summary.macAddress != nil && !options.isWaking
    let tiles = buildPlayAppTiles(
        pcName: name,
        state: snapshot?.state,
        remembered: remembered,
        tilesEnabled: controls.tilesEnabled || canWakeAndPlay,
        selectedAppId: controls.selectedAppId,
        words: words
    )
    return assemblePlayCard(
        PlayCardAssemblyInputs(
            summary: summary,
            name: name,
            connState: connState,
            access: access,
            snapshot: snapshot,
            mapped: mapped,
            controls: controls,
            tiles: tiles,
            options: options
        ),
        words: words
    )
}

private struct PlayCardAssemblyInputs {
    let summary: ConnectionSummary
    let name: String
    let connState: PlayConnectionState
    let access: ScreenAccessFacts
    let snapshot: PcScreenSnapshot?
    let mapped: MappedPlayStatus
    let controls: PlayCardControls
    let tiles: [PlayAppTileVisual]
    let options: PlayCardBuildOptions
}

private func assemblePlayCard(_ input: PlayCardAssemblyInputs, words: L10n) -> HomePlayCardModel {
    let commandSpec = buildPlayCommandSpec(
        summary: input.summary,
        connState: input.connState,
        access: input.access,
        state: input.snapshot?.state,
        controls: input.controls,
        pcFixAction: input.mapped.pcFixAction,
        isPlayWindowOpen: input.options.isPlayWindowOpen
    )
    let destinationAccessory = buildPlayDestinationAccessory(
        summary: input.summary,
        snapshot: input.snapshot,
        access: input.access,
        selectedTargetId: input.options.selectedDestinationId,
        words: words
    )
    return makePlayCardModel(
        summary: input.summary,
        name: input.name,
        mapped: input.mapped,
        controls: input.controls,
        tiles: input.tiles,
        commandSpec: commandSpec,
        destinationAccessory: destinationAccessory,
        words: words
    )
}

private func makePlayCardModel(
    summary: ConnectionSummary,
    name: String,
    mapped: MappedPlayStatus,
    controls: PlayCardControls,
    tiles: [PlayAppTileVisual],
    commandSpec: PlayCardCommandSpec,
    destinationAccessory: PlayCardDestinationAccessory?,
    words: L10n
) -> HomePlayCardModel {
    let accessibleSummary = "\(words.play), \(name), \(mapped.text)"
    let visual = PlayCardVisual(
        pcName: name,
        address: summary.address,
        statusText: mapped.text,
        statusTone: mapped.tone,
        statusMark: mapped.mark,
        pcFix: mapped.pcFix,
        soundButton: buildSoundButton(controls: controls, words: words),
        stopButton: buildStopButton(controls: controls, words: words),
        tiles: tiles,
        accessibilitySummary: accessibleSummary
    )
    return HomePlayCardModel(
        id: summary.id,
        name: name,
        statusSummary: accessibleSummary,
        copyableText: summary.address.isEmpty ? name : summary.address,
        visual: visual,
        commandSpec: commandSpec,
        soundHereIsOn: controls.soundHereOn,
        stopAlsoStopsSoundAlone: !controls.showStop && controls.soundHereOn,
        destinationAccessory: destinationAccessory
    )
}

private func defaultGrantedScreenAccess() -> ScreenAccessFacts {
    ScreenAccessFacts(
        hostScreenPresent: true,
        hostScreenSupported: true,
        hostScreenAvailable: true,
        hostSoundSupported: true,
        hostSoundAvailable: true,
        screenGranted: true
    )
}

private func mapPlayStatus(
    status: PlayCardStatus,
    summary: ConnectionSummary,
    options: PlayCardBuildOptions,
    words: L10n
) -> MappedPlayStatus {
    switch status {
    case .stoppedResponding:
        MappedPlayStatus(text: words.stoppedResponding, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .notConnected:
        MappedPlayStatus(text: words.notConnected, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    case .connecting:
        MappedPlayStatus(text: words.connecting, tone: DishTheme.primary, mark: .ring(DishTheme.primary))
    case .pcBusy, .pcConnectionLost, .offline, .needsPairing, .identityChanged, .updateDish, .updateSatellite:
        mapUnreachablePlayStatus(status: status, summary: summary, options: options, words: words)
    case .screenOffOnPc:
        MappedPlayStatus(text: words.screenOffOnThePc, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .screenNotSupported:
        MappedPlayStatus(text: words.screenNotSupported, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    case .screenNotAvailable:
        MappedPlayStatus(text: words.screenNotAvailable, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .starting:
        MappedPlayStatus(text: words.startingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .showingHere:
        MappedPlayStatus(text: words.showingHere, tone: DishTheme.onSurface, mark: .dot(DishTheme.success))
    case let .onCast(tvName):
        MappedPlayStatus(text: words.onTarget(tvName), tone: DishTheme.onSurface, mark: .dot(DishTheme.success))
    case .onAnotherDevice:
        MappedPlayStatus(text: words.onAnotherDevice, tone: DishTheme.onSurface, mark: .dot(DishTheme.success))
    case .couldntStart:
        MappedPlayStatus(text: words.couldntStart, tone: DishTheme.error, mark: .cross(DishTheme.error))
    case .couldntShowScreen:
        MappedPlayStatus(text: words.couldntShowTheScreen, tone: DishTheme.error, mark: .cross(DishTheme.error))
    case .connectionLost:
        MappedPlayStatus(text: words.connectionLost, tone: DishTheme.error, mark: .cross(DishTheme.error))
    case .stopped:
        MappedPlayStatus(text: words.stopped, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    case .stoppedByAdmin:
        MappedPlayStatus(
            text: words.stoppedOnPc(connectionTitle(summary)),
            tone: DishTheme.muted,
            mark: .ring(DishTheme.muted)
        )
    case .appClosed:
        MappedPlayStatus(text: words.appClosed, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    case .ready:
        MappedPlayStatus(text: words.ready, tone: DishTheme.muted, mark: .ring(DishTheme.primary))
    }
}

private func mapUnreachablePlayStatus(
    status: PlayCardStatus,
    summary: ConnectionSummary,
    options: PlayCardBuildOptions,
    words: L10n
) -> MappedPlayStatus {
    if options.isWaking {
        return wakingPlayStatus(stillWaiting: options.wakeStillWaiting, words: words)
    }
    let pc = homePcCardModel(
        summary,
        slotsById: [:],
        pairingInFlight: options.pairingInFlight,
        isWaking: false,
        wakeFailed: options.wakeFailed,
        words: words
    )
    return MappedPlayStatus(
        text: pc.visual.statusText,
        tone: pc.visual.statusTone,
        mark: unreachableMark(status: status, live: summary.live, tone: pc.visual.statusTone),
        pcFix: pc.visual.action,
        pcFixAction: pc.commandSpec.primary
    )
}

private func unreachableMark(status: PlayCardStatus, live: LinkState, tone: Color) -> PlayStatusMarkVisual {
    switch status {
    case .identityChanged: .cross(DishTheme.error)
    case .offline: .ring(DishTheme.muted)
    case .needsPairing where live == .found: .ring(DishTheme.muted)
    default: .triangle(tone)
    }
}

private func buildSoundButton(controls: PlayCardControls, words: L10n) -> PlaySoundButtonVisual? {
    guard controls.showSoundHere else { return nil }
    if controls.soundHereUnsupported {
        return PlaySoundButtonVisual(
            symbolName: "speaker.slash",
            isActive: false,
            isEnabled: false,
            tooltip: words.soundNotSupported
        )
    }
    if controls.soundHereStruckThrough {
        return PlaySoundButtonVisual(
            symbolName: "speaker.slash",
            isActive: false,
            isEnabled: !controls.actionsDisabled,
            tooltip: words.soundOff
        )
    }
    return PlaySoundButtonVisual(
        symbolName: controls.soundHereOn ? "speaker.wave.2.fill" : "speaker.wave.2",
        isActive: controls.soundHereOn,
        isEnabled: !controls.actionsDisabled,
        tooltip: words.soundHere
    )
}

private func buildStopButton(controls: PlayCardControls, words: L10n) -> PlayStopButtonVisual? {
    guard controls.showStop else { return nil }
    return PlayStopButtonVisual(isEnabled: !controls.actionsDisabled, tooltip: words.stopWord)
}

private func buildPlayCommandSpec(
    summary: ConnectionSummary,
    connState: PlayConnectionState,
    access: ScreenAccessFacts,
    state: ScreenStateResponse?,
    controls: PlayCardControls,
    pcFixAction: PcCardCommandSpec.PrimaryAction?,
    isPlayWindowOpen: Bool
) -> PlayCardCommandSpec {
    if let pcFixAction {
        return PlayCardCommandSpec(pcFix: pcFixAction)
    }
    guard connState == .connected, access.screenGranted else {
        return PlayCardCommandSpec()
    }
    let showingAnywhere = controls.selectedAppId != nil
    let showingHere = controls.status == .showingHere || isPlayWindowOpen
    let soundOffEverywhere = state?.audio.route == .off
    return PlayCardCommandSpec(
        pcFix: nil,
        canShowHere: showingAnywhere && !showingHere && summary.live == .connected,
        canSoundHere: canOfferSoundHere(
            hostSoundSupported: access.hostSoundSupported,
            controls: controls,
            showingHere: showingHere,
            soundOffEverywhere: soundOffEverywhere
        ),
        canSoundWithScreen: access.hostSoundSupported && showingAnywhere && soundOffEverywhere,
        canStop: controls.showStop || controls.soundHereOn
    )
}

private func canOfferSoundHere(
    hostSoundSupported: Bool,
    controls: PlayCardControls,
    showingHere: Bool,
    soundOffEverywhere: Bool
) -> Bool {
    guard hostSoundSupported, controls.showSoundHere, !controls.soundHereOn else { return false }
    return !(showingHere && soundOffEverywhere)
}

func buildPlayAppTiles(
    pcName: String,
    state: ScreenStateResponse?,
    remembered: RememberedScreenGrant?,
    tilesEnabled: Bool,
    selectedAppId: String?,
    words: L10n
) -> [PlayAppTileVisual] {
    let sourceApps: [ScreenApp] = if let liveApps = state?.apps, !liveApps.isEmpty {
        liveApps
    } else if let saved = remembered?.apps, !saved.isEmpty {
        saved
    } else {
        [ScreenApp(id: "desktop", kind: .desktop, name: words.desktopApp, running: false, closing: false)]
    }

    let video = state?.video ?? ScreenVideoPlace.none

    if sourceApps.count <= 3 {
        return sourceApps.map { app in
            makeAppTile(
                app,
                pcName: pcName,
                video: video,
                selectedAppId: selectedAppId,
                tilesEnabled: tilesEnabled,
                words: words
            )
        }
    }

    let visible = Array(sourceApps.prefix(2))
    let hidden = Array(sourceApps.dropFirst(2))
    let hiddenRunning = hidden.contains { $0.running && $0.kind != .desktop }
    let hiddenSelected = hidden.contains { $0.id == selectedAppId }
    let allAppsTile = PlayAppTileVisual(
        id: "__all_apps__",
        name: words.allApps,
        symbolName: "square.grid.2x2",
        isRunning: hiddenRunning,
        isSelected: hiddenSelected,
        isDisabled: !tilesEnabled,
        isAllApps: true,
        accessibilityLabel: hiddenRunning ? "\(words.allApps), \(words.running)" : words.allApps
    )
    return visible.map { app in
        makeAppTile(
            app,
            pcName: pcName,
            video: video,
            selectedAppId: selectedAppId,
            tilesEnabled: tilesEnabled,
            words: words
        )
    } + [allAppsTile]
}

private func makeAppTile(
    _ app: ScreenApp,
    pcName: String,
    video: ScreenVideoPlace,
    selectedAppId: String?,
    tilesEnabled: Bool,
    words: L10n
) -> PlayAppTileVisual {
    let displayName = app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
    let baseVoice: String = switch video {
    case let .cast(_, tvName, _): words.playAppOnPcShownOn(displayName, pcName, tvName)
    case .other: words.playAppOnPcShownOnAnotherDevice(displayName, pcName)
    case .selfDevice, .none: words.playAppOnPc(displayName, pcName)
    }
    let isRunning = app.running && app.kind != .desktop
    let voice: String = if app.closing {
        "\(baseVoice), \(words.closingEllipsis)"
    } else if isRunning {
        "\(baseVoice), \(words.running)"
    } else {
        baseVoice
    }
    return PlayAppTileVisual(
        id: app.id,
        name: displayName,
        symbolName: playAppSymbolName(app.kind),
        isRunning: isRunning,
        isSelected: selectedAppId == app.id,
        isDisabled: !tilesEnabled,
        isAllApps: false,
        accessibilityLabel: voice,
        hasArt: app.hasArt(for: .cover),
        artEtag: app.etag(for: .cover)
    )
}

func playAppSymbolName(_ kind: ScreenAppKind) -> String {
    switch kind {
    case .desktop: "macwindow"
    case .steamBigPicture: "gamecontroller"
    case .playnite: "rectangle.stack"
    case .game: "gamecontroller.fill"
    case .unknown: "app"
    }
}

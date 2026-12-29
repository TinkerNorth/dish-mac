// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishEngine
import SwiftUI

/// The macOS menu bar (D-25, D-50, D-61, D-63, D-83):
/// - App › Settings (`⌘,`) inside the single window
/// - File › Add a Controller (`⌘N`), Manage Connections, Custom Connection, Open (`⌘O`)
/// - Edit › Cut / Copy (responder or focused card) / Paste / Delete / Select All validated against AppKit responder state
/// - View › Home..Settings (`⌘1`–`⌘4`), Back (`⌘[`), Scan Again (`⌘R`), Make Text Bigger (`⌘+`), Make Text Smaller (`⌘−`)
/// - Controller › fixed-title card commands enabled when the focused controller offers them
/// - PC › fixed-title card commands (incl. Cancel `⌘.`) enabled when the focused PC offers them
struct ShellCommands: Commands {

    let playSession: PlaySessionStore
    let connections: ConnectionsStore
    let settings: SettingsStore
    let navigation: NavigationStore
    let notifications: DishNotificationCenter
    let editMenu: EditMenuState
    let show: (ExternalRequest) -> Void
    var openCustom: (() -> Void)?
    var playWindow: PlayWindowController?
    @FocusedValue(\.focusedCardTarget) private var focusedCard

    private let words = L10n.app

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(words.settings) { show(.showDestination(.settings)) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(isMainNavBlocked)
        }
        CommandGroup(replacing: .newItem) {
            Button(words.addAControllerMenu) { show(.showDestination(.controllers)) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(isMainNavBlocked)
            Button(words.addABindingMenu) { navigation.send(.openSetup(seedSlotId: nil)) }
                .disabled(isMainNavBlocked)
            Button(words.manageConnectionsMenu) {
                show(.showDestination(.connections))
            }
            .disabled(isMainNavBlocked)
            Button(words.customConnectionMenu) {
                if let openCustom {
                    openCustom()
                } else {
                    connections.openCustomConnection()
                }
            }
            .disabled(isMainNavBlocked)
            Divider()
            Button(words.openMenu) { run(.open) }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(isMainNavBlocked || !(focusedCard?.offers(.open) ?? false))
        }
        CommandGroup(replacing: .pasteboard) {
            Button(words.cutMenu) { Pasteboard.sendEditAction(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x", modifiers: .command)
                .disabled(!editMenu.capabilities.canCut)
            Button(words.copy, action: copySelectedOrFocusedCard)
                .keyboardShortcut("c", modifiers: .command)
                .disabled(!editMenu.capabilities.canCopy && focusedCard?.copyableText == nil)
            Button(words.pasteMenu) { Pasteboard.sendEditAction(#selector(NSText.paste(_:))) }
                .keyboardShortcut("v", modifiers: .command)
                .disabled(!editMenu.capabilities.canPaste)
            Button(words.deleteMenu) { Pasteboard.sendEditAction(#selector(NSText.delete(_:))) }
                .disabled(!editMenu.capabilities.canDelete)
            Divider()
            Button(words.selectAllMenu) { Pasteboard.sendEditAction(#selector(NSResponder.selectAll(_:))) }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(!editMenu.capabilities.canSelectAll)
        }
        CommandGroup(before: .sidebar) {
            Button(words.home) { show(.showDestination(.home)) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(isMainNavBlocked)
            Button(words.controllers) { show(.showDestination(.controllers)) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(isMainNavBlocked)
            Button(words.connections) { show(.showDestination(.connections)) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(isMainNavBlocked)
            Button(words.settings) { show(.showDestination(.settings)) }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(isMainNavBlocked)
            Button(words.back, action: runBackCommand)
                .keyboardShortcut("[", modifiers: .command)
                .disabled(isMainNavBlocked || navigation.state.path.isEmpty)
            Divider()
            Button(words.scanAgainMenu) { _ = connections.scanIfPermitted() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!connections.canTriggerBackgroundScan)
            Divider()
            Button(words.makeTextBiggerMenu) { settings.makeTextBigger() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(settings.preferences.textSize == .large)
            Button(words.makeTextSmallerMenu) { settings.makeTextSmaller() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(settings.preferences.textSize == .default)
            Divider()
        }
        CommandMenu(words.playMenu) {
            Button(words.showHereMenu) { run(.showHere) }
                .disabled(!playMenu.canShowHere)
            Button(words.soundHereMenu, action: runPlaySoundHere)
                .disabled(!playMenu.canSoundHere)
            Button(words.soundWithTheScreenMenu, action: runPlaySoundWithScreen)
                .disabled(!playMenu.canSoundWithScreen)
            Button(playMuteMenuTitle, action: runPlayMuteToggle)
                .disabled(!playMenu.canToggleMute)
            Divider()
            Button(playTelemetryMenuTitle) { playSession.toggleTelemetryHud() }
                .disabled(!playMenu.canToggleTelemetry)
            Button(words.showControlsMenu) { playWindow?.toggleOverlay() }
                .keyboardShortcut("o", modifiers: [.option, .command])
                .disabled(!playMenu.canLeaveStream)
            Button(words.videoStreamMenu) { playWindow?.summonAndOpenPopover(.videoStream) }
                .disabled(!playMenu.canLeaveStream)
            Button(words.audioStreamMenu) { playWindow?.summonAndOpenPopover(.audioStream) }
                .disabled(!playMenu.canLeaveStream)
            Button(words.toggleInputModeMenu) { playSession.toggleSessionMode() }
                .disabled(!playMenu.canLeaveStream)
            Button(playFullScreenMenuTitle) { playWindow?.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.control, .command])
                .disabled(!playMenu.canToggleFullScreen)
            Divider()
            Button(words.leaveStreamMenu, action: runPlayLeaveStream)
                .disabled(!playMenu.canLeaveStream)
            Button(words.closeAppMenu, action: runPlayCloseApp)
                .disabled(!playMenu.canCloseApp)
            Button(words.forceCloseMenu, action: runPlayForceCloseApp)
                .disabled(!playMenu.canForceClose)
            Divider()
            Button(words.stopWord, action: runPlayStop)
                .disabled(!playMenu.canStop)
        }
        CommandMenu(words.controllerMenu) {
            controllerMenuItem(words.bindMenu, command: .bind)
            controllerMenuItem(words.openBindingMenu, command: .openBinding)
            controllerMenuItem(words.editBindingMenu, command: .editBinding)
            controllerMenuItem(words.bindElsewhereMenu, command: .bindElsewhere)
            controllerMenuItem(words.tryAgainMenu, command: .tryAgain)
            Divider()
            controllerMenuItem(words.switchMenu, command: .switchToDirect)
            controllerMenuItem(words.checkButtonsMenu, command: .checkButtons)
            Divider()
            controllerMenuItem(words.unbindMenu, command: .unbind)
        }
        CommandMenu(words.pcMenu) {
            pcPairMenuItem()
            pcMenuItem(words.connectMenu, command: .connect)
            pcMenuItem(words.wakePcMenu, command: .wakePc)
            pcReconnectMenuItem()
            pcMenuItem(words.tryAgainMenu, command: .pcTryAgain)
            pcMenuItem(words.howToUpdateMenu, command: .howToUpdate)
            pcMenuItem(words.updateDishMenu, command: .updateDish)
            Divider()
            Button(words.cancelMenu) { run(.cancel) }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!offersPc(.cancel))
            pcMenuItem(words.disconnectMenu, command: .disconnect)
            Divider()
            pcMenuItem(words.forgetMenu, command: .forget)
        }
    }

    private func controllerMenuItem(_ title: String, command: CardCommandKind) -> some View {
        Button(title) { run(command) }
            .disabled(!offersController(command))
    }

    private func pcMenuItem(_ title: String, command: CardCommandKind) -> some View {
        Button(title) { run(command) }
            .disabled(!offersPc(command))
    }

    private func pcPairMenuItem() -> some View {
        Button(words.pairMenu) {
            run(offersPc(.pairAgain) ? .pairAgain : .pair)
        }
        .disabled(!(offersPc(.pair) || offersPc(.pairAgain)))
    }

    private func pcReconnectMenuItem() -> some View {
        Button(words.reconnectMenu) {
            run(offersPc(.reconnectNow) ? .reconnectNow : .reconnect)
        }
        .disabled(!(offersPc(.reconnect) || offersPc(.reconnectNow)))
    }

    private func offersController(_ command: CardCommandKind) -> Bool {
        guard let target = focusedCard, target.kind == .controller || target.kind == .binding else { return false }
        return target.offers(command)
    }

    private func offersPc(_ command: CardCommandKind) -> Bool {
        guard let target = focusedCard, target.kind == .pc else { return false }
        return target.offers(command)
    }

    private var isPlayWindowOpen: Bool {
        playSession.window.isOpen && playSession.window.connectionId != nil
    }

    private var isPlayWindowActive: Bool {
        guard isPlayWindowOpen, let controller = playWindow, controller.isKeyWindow else { return false }
        if let window = controller.window {
            return NSApp?.keyWindow === window
        }
        return true
    }

    private var playMenu: PlayMenuState {
        playMenuState(
            facts: playSession.window,
            isPlayWindowActive: isPlayWindowActive,
            focusedCard: focusedCard
        )
    }

    private var playFullScreenMenuTitle: String {
        (playWindow?.isFullScreen ?? false) ? words.exitFullScreenMenu : words.fullScreenMenu
    }

    private var playTelemetryMenuTitle: String {
        playSession.telemetryHudEnabled ? words.hideTelemetryMenu : words.showTelemetryMenu
    }

    private var playMuteMenuTitle: String {
        playMenu.isMuted ? words.unmuteAction : words.muteAction
    }

    private func runPlaySoundHere() {
        if playMenu.soundHereTargetsPlayWindow, let cid = playSession.window.connectionId {
            playSession.setSoundWithScreen(connectionId: cid)
        } else {
            run(.soundHere)
        }
    }

    private func runPlaySoundWithScreen() {
        if playMenu.soundWithScreenTargetsPlayWindow, let cid = playSession.window.connectionId {
            playSession.setSoundWithScreen(connectionId: cid)
        } else {
            run(.soundWithScreen)
        }
    }

    private func runPlayMuteToggle() {
        guard let cid = playSession.window.connectionId else { return }
        if playSession.window.isMoonlight {
            playSession.setSoundMutedForMoonlight(!playMenu.isMuted, connectionId: cid)
            return
        }
        if playMenu.isMuted {
            playSession.setSoundWithScreen(connectionId: cid)
        } else {
            playSession.setSoundOff(connectionId: cid)
        }
    }

    private func runPlayCloseApp() {
        if playMenu.closeTargetsLibraryCard {
            run(.closeApp)
        } else {
            playWindow?.requestCloseCurrentApp()
        }
    }

    private func runPlayForceCloseApp() {
        if playMenu.forceCloseTargetsLibraryCard {
            run(.forceCloseApp)
        } else {
            playWindow?.requestForceCloseCurrentApp()
        }
    }

    private var isMainNavBlocked: Bool {
        let pairing = connections.pairing
        return isPlayWindowActive
            || navigation.state.showingWelcome
            || pairing.customConnectionSheet.isPresented
            || (pairing.openPairing != nil && pairing.pairingOverlayVisible)
            || (pairing.moonlightPin != nil && pairing.moonlightPinOverlayVisible)
            || playSession.overlay.activeJoinPrompt != nil
            || NSApp?.modalWindow != nil
    }

    private func runBackCommand() {
        if case .setup = navigation.state.path.last, connections.trySetupStepBack() {
            return
        }
        navigation.send(.pop)
    }

    private func runPlayLeaveStream() {
        guard let cid = playSession.window.connectionId else { return }
        playSession.leaveStream(connectionId: cid, keepSoundAlone: false)
    }

    private func runPlayStop() {
        if playMenu.stopTargetsPlayWindow, let cid = playSession.window.connectionId {
            playSession.stopScreen(connectionId: cid, alsoStopSoundHere: false)
        } else {
            run(.stopScreen)
        }
    }

    private func run(_ command: CardCommandKind) {
        focusedCard?.perform(command)
    }

    private func copySelectedOrFocusedCard() {
        let fallback = focusedCard?.copyableText
        if Pasteboard.copySelectedOrFallback(fallback), let copied = fallback {
            notifications.info(title: words.copiedToast(copied), key: "copy.card")
        }
    }
}

/// Pure enablement and routing for macOS `Play` menu items (D-94, D-96).
struct PlayMenuState: Equatable {
    let canShowHere: Bool
    let canSoundHere: Bool
    let canSoundWithScreen: Bool
    let canToggleMute: Bool
    let isMuted: Bool
    let canToggleTelemetry: Bool
    let canToggleFullScreen: Bool
    let canLeaveStream: Bool
    let canCloseApp: Bool
    let canForceClose: Bool
    let canStop: Bool
    let soundHereTargetsPlayWindow: Bool
    let soundWithScreenTargetsPlayWindow: Bool
    let stopTargetsPlayWindow: Bool
    let closeTargetsLibraryCard: Bool
    let forceCloseTargetsLibraryCard: Bool
}

func playMenuState(
    facts: PlayWindowFacts,
    isPlayWindowActive: Bool,
    focusedCard: FocusedCardTarget?
) -> PlayMenuState {
    let isOpen = facts.isOpen && facts.connectionId != nil
    let activeWindow = isOpen && isPlayWindowActive
    let audio = playWindowAudioMenuFlags(facts: facts, activeWindow: activeWindow)
    let windowFlags = playMenuWindowCloseFlags(facts: facts, activeWindow: activeWindow)
    let cardFlags = playMenuCardFlags(focusedCard: focusedCard, activeWindow: activeWindow)
    let soundWithScreenWindow = audio.off && !facts.isMoonlight
    return PlayMenuState(
        canShowHere: cardFlags.showHere,
        canSoundHere: audio.elsewhere || cardFlags.soundHere,
        canSoundWithScreen: soundWithScreenWindow || cardFlags.soundWithScreen,
        canToggleMute: audio.here || audio.off,
        isMuted: audio.off,
        canToggleTelemetry: isOpen,
        canToggleFullScreen: isOpen,
        canLeaveStream: isOpen,
        canCloseApp: windowFlags.closeApp || cardFlags.libraryClose,
        canForceClose: windowFlags.forceClose || cardFlags.libraryForceClose,
        canStop: activeWindow || cardFlags.stopScreen,
        soundHereTargetsPlayWindow: audio.elsewhere,
        soundWithScreenTargetsPlayWindow: soundWithScreenWindow,
        stopTargetsPlayWindow: activeWindow,
        closeTargetsLibraryCard: cardFlags.libraryClose,
        forceCloseTargetsLibraryCard: cardFlags.libraryForceClose
    )
}

private struct PlayMenuCardFlags {
    let showHere: Bool
    let soundHere: Bool
    let soundWithScreen: Bool
    let stopScreen: Bool
    let libraryClose: Bool
    let libraryForceClose: Bool
}

private func playMenuWindowCloseFlags(
    facts: PlayWindowFacts,
    activeWindow: Bool
) -> (closeApp: Bool, forceClose: Bool) {
    guard activeWindow, !facts.isDesktop else { return (false, false) }
    return (
        closeApp: facts.appId != nil && facts.closingAppName == nil,
        forceClose: facts.stillRunningAppId != nil
    )
}

private func playMenuCardFlags(
    focusedCard: FocusedCardTarget?,
    activeWindow: Bool
) -> PlayMenuCardFlags {
    let playCard = cardKindChecker(focusedCard, kind: .play)
    let libraryCard = cardKindChecker(focusedCard, kind: .libraryApp)
    let inactive = !activeWindow
    return PlayMenuCardFlags(
        showHere: inactive && playCard(.showHere),
        soundHere: inactive && playCard(.soundHere),
        soundWithScreen: inactive && playCard(.soundWithScreen),
        stopScreen: playCard(.stopScreen),
        libraryClose: inactive && libraryCard(.closeApp),
        libraryForceClose: inactive && libraryCard(.forceCloseApp)
    )
}

private func cardKindChecker(
    _ focusedCard: FocusedCardTarget?,
    kind: FocusedCardTarget.Kind
) -> (CardCommandKind) -> Bool {
    { cmd in
        guard let target = focusedCard, target.kind == kind else { return false }
        return target.offers(cmd)
    }
}

private func playWindowAudioMenuFlags(
    facts: PlayWindowFacts,
    activeWindow: Bool
) -> (off: Bool, here: Bool, elsewhere: Bool) {
    guard activeWindow, facts.hostSoundSupported else { return (false, false, false) }
    if facts.isMoonlight {
        let muted = facts.audioStream.locallyMuted
        return (off: muted, here: !muted, elsewhere: false)
    }
    let off = facts.audioRoute == .off
    let here = facts.audioOn == .selfDevice
    let elsewhere = !here && !off
    return (off: off, here: here, elsewhere: elsewhere)
}

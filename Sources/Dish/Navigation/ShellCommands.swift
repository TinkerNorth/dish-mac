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

    let model: AppModel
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
        }
        CommandGroup(replacing: .newItem) {
            Button(words.addAControllerMenu) { navigation.send(.openSetup(seedSlotId: nil)) }
                .keyboardShortcut("n", modifiers: .command)
            Button(words.manageConnectionsMenu) {
                show(.showDestination(.connections))
            }
            Button(words.customConnectionMenu) {
                if let openCustom {
                    openCustom()
                } else {
                    model.openCustomConnection()
                }
            }
            Divider()
            Button(words.openMenu) { run(.open) }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!(focusedCard?.offers(.open) ?? false))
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
            Button(words.controllers) { show(.showDestination(.controllers)) }
                .keyboardShortcut("2", modifiers: .command)
            Button(words.connections) { show(.showDestination(.connections)) }
                .keyboardShortcut("3", modifiers: .command)
            Button(words.settings) { show(.showDestination(.settings)) }
                .keyboardShortcut("4", modifiers: .command)
            Button(words.back) { navigation.send(.pop) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(navigation.state.path.isEmpty)
            Divider()
            Button(words.scanAgainMenu) { _ = model.scanIfPermitted() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.canTriggerBackgroundScan)
            Divider()
            Button(words.makeTextBiggerMenu) { model.makeTextBigger() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(model.preferenceFacts.textSize == .large)
            Button(words.makeTextSmallerMenu) { model.makeTextSmaller() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(model.preferenceFacts.textSize == .default)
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
            Button(playTelemetryMenuTitle) { model.togglePlayTelemetryHud() }
                .disabled(!playMenu.canToggleTelemetry)
            Button(words.showControlsMenu) { playWindow?.toggleOverlay() }
                .keyboardShortcut("o", modifiers: [.option, .command])
                .disabled(!playMenu.canLeaveStream)
            Button(words.toggleInputModeMenu) { model.togglePlaySessionMode() }
                .disabled(!playMenu.canLeaveStream)
            Button(playFullScreenMenuTitle) { playWindow?.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.control, .command])
                .disabled(!playMenu.canToggleFullScreen)
            Divider()
            Button(words.leaveStreamMenu, action: runPlayLeaveStream)
                .disabled(!playMenu.canLeaveStream)
            Button(words.closeAppMenu) { playWindow?.requestCloseCurrentApp() }
                .disabled(!playMenu.canCloseApp)
            Button(words.forceCloseMenu) { playWindow?.requestForceCloseCurrentApp() }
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
            controllerMenuItem(words.allowMenu, command: .allow)
            controllerMenuItem(words.pairMenu, command: .pair)
            controllerMenuItem(words.reconnectMenu, command: .reconnect)
            controllerMenuItem(words.seeWhyMenu, command: .seeWhy)
            controllerMenuItem(words.seeAllMenu, command: .seeAll)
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

    private func offersPlay(_ command: CardCommandKind) -> Bool {
        guard let target = focusedCard, target.kind == .play else { return false }
        return target.offers(command)
    }

    private var isPlayWindowOpen: Bool {
        model.playWindowFacts.isOpen && model.playWindowFacts.connectionId != nil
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
            facts: model.playWindowFacts,
            isPlayWindowActive: isPlayWindowActive,
            focusedCard: focusedCard
        )
    }

    private var playFullScreenMenuTitle: String {
        (playWindow?.isFullScreen ?? false) ? words.exitFullScreenMenu : words.fullScreenMenu
    }

    private var playTelemetryMenuTitle: String {
        model.playTelemetryHudEnabled ? words.hideTelemetryMenu : words.showTelemetryMenu
    }

    private var playMuteMenuTitle: String {
        playMenu.isMuted ? words.unmuteAction : words.muteAction
    }

    private func runPlaySoundHere() {
        if playMenu.soundHereTargetsPlayWindow, let cid = model.playWindowFacts.connectionId {
            model.setScreenSoundWithScreen(connectionId: cid)
        } else {
            run(.soundHere)
        }
    }

    private func runPlaySoundWithScreen() {
        if playMenu.soundWithScreenTargetsPlayWindow, let cid = model.playWindowFacts.connectionId {
            model.setScreenSoundWithScreen(connectionId: cid)
        } else {
            run(.soundWithScreen)
        }
    }

    private func runPlayMuteToggle() {
        guard let cid = model.playWindowFacts.connectionId else { return }
        if playMenu.isMuted {
            model.setScreenSoundWithScreen(connectionId: cid)
        } else {
            model.setScreenSoundOff(connectionId: cid)
        }
    }

    private func runPlayLeaveStream() {
        guard let cid = model.playWindowFacts.connectionId else { return }
        model.stopScreen(connectionId: cid, alsoStopSoundHere: false)
    }

    private func runPlayStop() {
        if playMenu.stopTargetsPlayWindow, let cid = model.playWindowFacts.connectionId {
            model.stopScreen(connectionId: cid, alsoStopSoundHere: false)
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
}

func playMenuState(
    facts: PlayWindowFacts,
    isPlayWindowActive: Bool,
    focusedCard: FocusedCardTarget?
) -> PlayMenuState {
    let isOpen = facts.isOpen && facts.connectionId != nil
    let activeWindow = isOpen && isPlayWindowActive
    let playCardOffers: (CardCommandKind) -> Bool = { cmd in
        guard let target = focusedCard, target.kind == .play else { return false }
        return target.offers(cmd)
    }
    let windowSoundOff = activeWindow && facts.hostSoundSupported && facts.audioRoute == .off
    let windowSoundHere = activeWindow && facts.hostSoundSupported && facts.audioOn == .selfDevice
    let windowSoundElsewhere = activeWindow
        && facts.hostSoundSupported
        && facts.audioOn != .selfDevice
        && facts.audioRoute != .off
    let windowCanCloseApp = activeWindow
        && !facts.isDesktop
        && facts.appId != nil
        && facts.closingAppName == nil
    let windowCanForceClose = activeWindow
        && !facts.isDesktop
        && facts.stillRunningAppId != nil
    return PlayMenuState(
        canShowHere: !activeWindow && playCardOffers(.showHere),
        canSoundHere: windowSoundElsewhere || (!activeWindow && playCardOffers(.soundHere)),
        canSoundWithScreen: windowSoundOff || (!activeWindow && playCardOffers(.soundWithScreen)),
        canToggleMute: windowSoundHere || windowSoundOff,
        isMuted: windowSoundOff,
        canToggleTelemetry: isOpen,
        canToggleFullScreen: isOpen,
        canLeaveStream: isOpen,
        canCloseApp: windowCanCloseApp,
        canForceClose: windowCanForceClose,
        canStop: activeWindow || playCardOffers(.stopScreen),
        soundHereTargetsPlayWindow: windowSoundElsewhere,
        soundWithScreenTargetsPlayWindow: windowSoundOff,
        stopTargetsPlayWindow: activeWindow
    )
}

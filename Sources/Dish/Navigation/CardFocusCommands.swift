// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Every card command shared across `.contextMenu` (D-49, D-88), VoiceOver
/// `.accessibilityActions` (D-52), and the menu bar (D-50, D-61).
enum CardCommandKind: Hashable, Sendable {
    case open
    // Controller & binding fixes
    case allow
    case switchToDirect
    case seeWhy
    case seeAll
    // Controller & binding actions
    case bind
    case openBinding
    case editBinding
    case bindElsewhere
    case tryAgain
    case unbind
    case checkButtons
    // PC & binding-link actions
    case pair
    case pairAgain
    case connect
    case wakePc
    case cancel
    case reconnect
    case reconnectNow
    case pcTryAgain
    case howToUpdate
    case updateDish
    case disconnect
    case forget
    // Play card & screen actions (D-91, D-94)
    case showHere
    case soundHere
    case soundWithScreen
    case stopScreen
    // Library poster card actions (D-103, D-104)
    case playApp
    case gameSettings
    case resetGameSettings
    case closeApp
    case forceCloseApp
}

struct CardCommandItem: Equatable, Identifiable {
    let kind: CardCommandKind
    let title: String
    let destructive: Bool

    var id: CardCommandKind {
        kind
    }

    init(kind: CardCommandKind, title: String, destructive: Bool = false) {
        self.kind = kind
        self.title = title
        self.destructive = destructive
    }
}

struct CardCommandGroup: Equatable, Identifiable {
    let id: Int
    let items: [CardCommandItem]
}

/// Pure controller-card command inputs for D-49 / D-50 / D-52 / D-88 (`C0`–`C15`).
struct ControllerCardCommandSpec: Equatable {
    let connected: Bool
    let bound: Bool
    let canSwitchToDirect: Bool

    init(connected: Bool = true, bound: Bool, canSwitchToDirect: Bool = false) {
        self.connected = connected
        self.bound = bound
        self.canSwitchToDirect = canSwitchToDirect
    }
}

/// Pure binding-card command inputs for D-49 / D-50 / D-52 / D-88 (`B0`–`B29`).
struct BindingCardCommandSpec: Equatable {
    enum Fix: Equatable {
        case pair
        case reconnect
        case switchToDirect
        case allow
        case seeWhy
        case seeAll
    }

    enum PrimaryAction: Equatable {
        case bindElsewhere
        case tryAgain
    }

    let fix: Fix?
    let primary: PrimaryAction?

    init(fix: Fix? = nil, primary: PrimaryAction? = nil) {
        self.fix = fix
        self.primary = primary
    }
}

/// Pure PC-card command inputs for D-49 / D-50 / D-52.
struct PcCardCommandSpec: Equatable {
    enum PrimaryAction: Equatable {
        case pair
        case pairAgain
        case connect
        case wakePc
        case cancel
        case reconnect
        case reconnectNow
        case tryAgain
        case howToUpdate
        case updateDish
    }

    let primary: PrimaryAction?
    let canDisconnect: Bool
    let canForget: Bool

    init(primary: PrimaryAction? = nil, canDisconnect: Bool = false, canForget: Bool = false) {
        self.primary = primary
        self.canDisconnect = canDisconnect
        self.canForget = canForget
    }
}

/// Builds the exact D-49 / D-61 / D-88 command groups for a controller card (`C0`–`C15`).
func controllerCardCommandGroups(_ spec: ControllerCardCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.openMenu)])
    ]
    guard spec.connected else {
        return groups
    }
    var middle: [CardCommandItem] = []
    if spec.canSwitchToDirect {
        middle.append(CardCommandItem(kind: .switchToDirect, title: words.switchMenu))
    }
    if spec.bound {
        middle.append(CardCommandItem(kind: .openBinding, title: words.openBindingMenu))
    } else {
        middle.append(CardCommandItem(kind: .bind, title: words.bindMenu))
    }
    groups.append(CardCommandGroup(id: 1, items: middle))
    if spec.bound {
        groups.append(CardCommandGroup(id: 2, items: [CardCommandItem(kind: .unbind, title: words.unbindMenu, destructive: true)]))
    }
    return groups
}

/// Builds the exact D-49 / D-61 / D-88 command groups for a binding card (`B0`–`B29`).
func bindingCardCommandGroups(_ spec: BindingCardCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var middle: [CardCommandItem] = []
    if let fix = spec.fix {
        middle.append(bindingFixItem(fix, words: words))
    }
    if let primary = spec.primary {
        middle.append(bindingPrimaryItem(primary, words: words))
    }
    middle.append(CardCommandItem(kind: .editBinding, title: words.editBindingMenu))
    return [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.openMenu)]),
        CardCommandGroup(id: 1, items: middle),
        CardCommandGroup(id: 2, items: [CardCommandItem(kind: .unbind, title: words.unbindMenu, destructive: true)])
    ]
}

/// Detail-specific menu bar commands for `EditBindingPage`: exposes only
/// in-page actions (`Pair`, `Reconnect`, `Switch`, `Allow`, and `Unbind` when
/// originally bound) and excludes card-level navigation/overflow actions.
func editBindingDetailCommandGroups(
    _ spec: BindingCardCommandSpec,
    isBound: Bool,
    words: L10n = .app
) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = []
    if let fix = spec.fix {
        switch fix {
        case .pair, .reconnect, .switchToDirect, .allow:
            groups.append(CardCommandGroup(id: 1, items: [bindingFixItem(fix, words: words)]))
        case .seeWhy, .seeAll:
            break
        }
    }
    if isBound {
        groups.append(CardCommandGroup(id: 2, items: [CardCommandItem(kind: .unbind, title: words.unbindMenu, destructive: true)]))
    }
    return groups
}

/// Builds the exact D-49 / D-61 command groups for a PC card (`P0`–`P29`).
func pcCardCommandGroups(_ spec: PcCardCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.openMenu)])
    ]
    var middle: [CardCommandItem] = []
    if let primary = spec.primary {
        middle.append(pcPrimaryItem(primary, words: words))
    }
    if spec.canDisconnect {
        middle.append(CardCommandItem(kind: .disconnect, title: words.disconnectMenu))
    }
    if !middle.isEmpty {
        groups.append(CardCommandGroup(id: 1, items: middle))
    }
    if spec.canForget {
        groups.append(CardCommandGroup(id: 2, items: [CardCommandItem(kind: .forget, title: words.forgetMenu, destructive: true)]))
    }
    return groups
}

/// Pure Play-card command inputs for D-49 / D-50 / D-52 / D-91 / D-94 (`A1`–`A34`).
struct PlayCardCommandSpec: Equatable {
    let pcFix: PcCardCommandSpec.PrimaryAction?
    let canShowHere: Bool
    let canSoundHere: Bool
    let canSoundWithScreen: Bool
    let canStop: Bool
    let canCloseApp: Bool

    init(
        pcFix: PcCardCommandSpec.PrimaryAction? = nil,
        canShowHere: Bool = false,
        canSoundHere: Bool = false,
        canSoundWithScreen: Bool = false,
        canStop: Bool = false,
        canCloseApp: Bool = false
    ) {
        self.pcFix = pcFix
        self.canShowHere = canShowHere
        self.canSoundHere = canSoundHere
        self.canSoundWithScreen = canSoundWithScreen
        self.canStop = canStop
        self.canCloseApp = canCloseApp
    }
}

/// Builds the exact D-49 / D-61 / D-91 command groups for a Play card (`A1`–`A34`).
func playCardCommandGroups(_ spec: PlayCardCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.openMenu)])
    ]
    var middle: [CardCommandItem] = []
    if let fix = spec.pcFix {
        middle.append(pcPrimaryItem(fix, words: words))
    }
    if spec.canShowHere {
        middle.append(CardCommandItem(kind: .showHere, title: words.showHereMenu))
    }
    if spec.canSoundHere {
        middle.append(CardCommandItem(kind: .soundHere, title: words.soundHereMenu))
    }
    if spec.canSoundWithScreen {
        middle.append(CardCommandItem(kind: .soundWithScreen, title: words.soundWithTheScreenMenu))
    }
    if spec.canStop {
        middle.append(CardCommandItem(kind: .stopScreen, title: words.stopWord))
    }
    if !middle.isEmpty {
        groups.append(CardCommandGroup(id: 1, items: middle))
    }
    return groups
}

/// Pure library-card command inputs for D-103 / D-104 poster & launcher tiles.
struct LibraryAppCommandSpec: Equatable {
    let canResetSettings: Bool
    let canCloseApp: Bool
    let canForceClose: Bool

    init(canResetSettings: Bool = false, canCloseApp: Bool = false, canForceClose: Bool = false) {
        self.canResetSettings = canResetSettings
        self.canCloseApp = canCloseApp
        self.canForceClose = canForceClose
    }
}

/// Builds the exact D-49 / D-61 / D-104 command groups for a library game/app tile.
func libraryAppCommandGroups(_ spec: LibraryAppCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.playMenu)])
    ]
    var middle: [CardCommandItem] = [
        CardCommandItem(kind: .gameSettings, title: words.gameSettingsMenu)
    ]
    if spec.canResetSettings {
        middle.append(CardCommandItem(kind: .resetGameSettings, title: words.resetToDefaultMenu))
    }
    groups.append(CardCommandGroup(id: 1, items: middle))
    if spec.canForceClose {
        let item = CardCommandItem(kind: .forceCloseApp, title: words.forceCloseMenu, destructive: true)
        groups.append(CardCommandGroup(id: 2, items: [item]))
    } else if spec.canCloseApp {
        let item = CardCommandItem(kind: .closeApp, title: words.closeAppMenu, destructive: true)
        groups.append(CardCommandGroup(id: 2, items: [item]))
    }
    return groups
}

/// VoiceOver Actions list (D-52): every command after Open, in exact menu order.
func accessibilityCardCommands(from groups: [CardCommandGroup]) -> [CardCommandItem] {
    groups.flatMap(\.items).filter { $0.kind != .open }
}

private func bindingFixItem(_ fix: BindingCardCommandSpec.Fix, words: L10n) -> CardCommandItem {
    switch fix {
    case .pair: CardCommandItem(kind: .pair, title: words.pairMenu)
    case .reconnect: CardCommandItem(kind: .reconnect, title: words.reconnectMenu)
    case .switchToDirect: CardCommandItem(kind: .switchToDirect, title: words.switchMenu)
    case .allow: CardCommandItem(kind: .allow, title: words.allowMenu)
    case .seeWhy: CardCommandItem(kind: .seeWhy, title: words.seeWhyMenu)
    case .seeAll: CardCommandItem(kind: .seeAll, title: words.seeAllMenu)
    }
}

private func bindingPrimaryItem(_ action: BindingCardCommandSpec.PrimaryAction, words: L10n) -> CardCommandItem {
    switch action {
    case .bindElsewhere: CardCommandItem(kind: .bindElsewhere, title: words.bindElsewhereMenu)
    case .tryAgain: CardCommandItem(kind: .tryAgain, title: words.tryAgainMenu)
    }
}

private func pcPrimaryItem(_ action: PcCardCommandSpec.PrimaryAction, words: L10n) -> CardCommandItem {
    switch action {
    case .pair: CardCommandItem(kind: .pair, title: words.pairMenu)
    case .pairAgain: CardCommandItem(kind: .pairAgain, title: words.pairAgainMenu)
    case .connect: CardCommandItem(kind: .connect, title: words.connectMenu)
    case .wakePc: CardCommandItem(kind: .wakePc, title: words.wakePcMenu)
    case .cancel: CardCommandItem(kind: .cancel, title: words.cancelMenu)
    case .reconnect: CardCommandItem(kind: .reconnect, title: words.reconnectMenu)
    case .reconnectNow: CardCommandItem(kind: .reconnectNow, title: words.reconnectNowMenu)
    case .tryAgain: CardCommandItem(kind: .pcTryAgain, title: words.tryAgainMenu)
    case .howToUpdate: CardCommandItem(kind: .howToUpdate, title: words.howToUpdateMenu)
    case .updateDish: CardCommandItem(kind: .updateDish, title: words.updateDishMenu)
    }
}

/// The focused card or detail-page object that the Menu Bar acts on (D-50).
struct FocusedCardTarget {
    enum Kind: Equatable {
        case binding
        case controller
        case pc
        case play
        case libraryApp
    }

    let id: String
    let kind: Kind
    let groups: [CardCommandGroup]
    /// True on a card grid where File › Open ⌘O opens the card; false on detail pages already open.
    let canOpen: Bool
    /// Text copied by Edit › Copy (⌘C) when this card or detail view is focused.
    let copyableText: String?
    let perform: @MainActor (CardCommandKind) -> Void

    init(
        id: String,
        kind: Kind,
        groups: [CardCommandGroup],
        canOpen: Bool,
        copyableText: String? = nil,
        perform: @escaping @MainActor (CardCommandKind) -> Void
    ) {
        self.id = id
        self.kind = kind
        self.groups = groups
        self.canOpen = canOpen
        self.copyableText = copyableText
        self.perform = perform
    }

    private var offeredKinds: Set<CardCommandKind> {
        Set(groups.flatMap(\.items).map(\.kind))
    }

    func offers(_ command: CardCommandKind) -> Bool {
        if command == .open {
            return canOpen && offeredKinds.contains(.open)
        }
        return offeredKinds.contains(command)
    }
}

private struct FocusedCardTargetKey: FocusedValueKey {
    typealias Value = FocusedCardTarget
}

extension FocusedValues {
    var focusedCardTarget: FocusedCardTarget? {
        get { self[FocusedCardTargetKey.self] }
        set { self[FocusedCardTargetKey.self] = newValue }
    }
}

/// Renders a card's context menu and VoiceOver actions from the exact same command groups.
struct CardCommandMenuModifier: ViewModifier {
    let groups: [CardCommandGroup]
    let perform: @MainActor (CardCommandKind) -> Void

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 {
                        Divider()
                    }
                    ForEach(group.items) { item in
                        Button(role: item.destructive ? .destructive : nil) {
                            perform(item.kind)
                        } label: {
                            Text(item.title)
                        }
                    }
                }
            }
            .accessibilityActions {
                ForEach(accessibilityCardCommands(from: groups)) { item in
                    Button(item.title) {
                        perform(item.kind)
                    }
                }
            }
    }
}

extension View {
    func cardCommands(_ groups: [CardCommandGroup], perform: @escaping @MainActor (CardCommandKind) -> Void) -> some View {
        modifier(CardCommandMenuModifier(groups: groups, perform: perform))
    }
}

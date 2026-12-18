// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Every card command shared across `.contextMenu` (D-49), VoiceOver
/// `.accessibilityActions` (D-52), and the menu bar (D-50, D-61).
enum CardCommandKind: Hashable, Sendable {
    case open
    // Controller fixes
    case allow
    case useDirect
    case checkButtons
    case seeWhy
    case seeAll
    // Controller actions
    case bind
    case bindElsewhere
    case tryAgain
    case configureBinding
    case unbind
    // PC actions
    case pair
    case pairAgain
    case connect
    case cancel
    case reconnect
    case reconnectNow
    case pcTryAgain
    case howToUpdate
    case updateDish
    case disconnect
    case forget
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

/// Pure controller-card command inputs for D-49 / D-50 / D-52.
struct ControllerCardCommandSpec: Equatable {
    enum Fix: Equatable {
        case allow
        case useDirect
        case checkButtons
        case seeWhy
        case seeAll
    }

    enum KeyAction: Equatable {
        case bind
        case bindElsewhere
        case tryAgain
    }

    let bound: Bool
    let fix: Fix?
    let keyAction: KeyAction?

    init(bound: Bool, fix: Fix? = nil, keyAction: KeyAction? = nil) {
        self.bound = bound
        self.fix = fix
        self.keyAction = keyAction
    }
}

/// Pure PC-card command inputs for D-49 / D-50 / D-52.
struct PcCardCommandSpec: Equatable {
    enum PrimaryAction: Equatable {
        case pair
        case pairAgain
        case connect
        case cancel
        case reconnect
        case reconnectNow
        case tryAgain
        case howToUpdate
        case updateDish
    }

    let primary: PrimaryAction?
    let canDisconnect: Bool
    let isPaired: Bool

    init(primary: PrimaryAction? = nil, canDisconnect: Bool = false, isPaired: Bool = false) {
        self.primary = primary
        self.canDisconnect = canDisconnect
        self.isPaired = isPaired
    }
}

/// Builds the exact D-49 / D-61 command groups for a controller card.
func controllerCardCommandGroups(_ spec: ControllerCardCommandSpec, words: L10n = .app) -> [CardCommandGroup] {
    var groups: [CardCommandGroup] = [
        CardCommandGroup(id: 0, items: [CardCommandItem(kind: .open, title: words.openMenu)])
    ]
    var middle: [CardCommandItem] = []
    if let fix = spec.fix {
        middle.append(controllerFixItem(fix, words: words))
    }
    if let action = spec.keyAction {
        middle.append(controllerKeyActionItem(action, words: words))
    }
    if spec.bound {
        middle.append(CardCommandItem(kind: .configureBinding, title: words.configureBindingMenu))
    }
    if !middle.isEmpty {
        groups.append(CardCommandGroup(id: 1, items: middle))
    }
    if spec.bound {
        groups.append(CardCommandGroup(id: 2, items: [CardCommandItem(kind: .unbind, title: words.unbindMenu, destructive: true)]))
    }
    return groups
}

/// Builds the exact D-49 / D-61 command groups for a PC card.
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
    if spec.isPaired {
        groups.append(CardCommandGroup(id: 2, items: [CardCommandItem(kind: .forget, title: words.forgetMenu, destructive: true)]))
    }
    return groups
}

/// VoiceOver Actions list (D-52): every command after Open, in exact menu order.
func accessibilityCardCommands(from groups: [CardCommandGroup]) -> [CardCommandItem] {
    groups.flatMap(\.items).filter { $0.kind != .open }
}

private func controllerFixItem(_ fix: ControllerCardCommandSpec.Fix, words: L10n) -> CardCommandItem {
    switch fix {
    case .allow: CardCommandItem(kind: .allow, title: words.allowMenu)
    case .useDirect: CardCommandItem(kind: .useDirect, title: words.useDirectMenu)
    case .checkButtons: CardCommandItem(kind: .checkButtons, title: words.checkButtonsMenu)
    case .seeWhy: CardCommandItem(kind: .seeWhy, title: words.seeWhyMenu)
    case .seeAll: CardCommandItem(kind: .seeAll, title: words.seeAllMenu)
    }
}

private func controllerKeyActionItem(_ action: ControllerCardCommandSpec.KeyAction, words: L10n) -> CardCommandItem {
    switch action {
    case .bind: CardCommandItem(kind: .bind, title: words.bindMenu)
    case .bindElsewhere: CardCommandItem(kind: .bindElsewhere, title: words.bindElsewhereMenu)
    case .tryAgain: CardCommandItem(kind: .tryAgain, title: words.tryAgainMenu)
    }
}

private func pcPrimaryItem(_ action: PcCardCommandSpec.PrimaryAction, words: L10n) -> CardCommandItem {
    switch action {
    case .pair: CardCommandItem(kind: .pair, title: words.pairMenu)
    case .pairAgain: CardCommandItem(kind: .pairAgain, title: words.pairAgainMenu)
    case .connect: CardCommandItem(kind: .connect, title: words.connectMenu)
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
        case controller
        case pc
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

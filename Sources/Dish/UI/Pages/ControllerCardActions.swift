// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

/// Shared command dispatcher for unified 340 pt controller cards (`HomePage` + `ControllersPage`).
@MainActor
func runControllerFix(_ card: HomeControllerCardModel, model: AppModel, navigation: NavigationStore) {
    switch card.commandSpec.fix {
    case .allow: model.setSlotSwitch(.mic, on: true, slotId: card.id)
    case .useDirect: _ = model.pickInputPath(slotId: card.id, .direct)
    case .checkButtons: navigation.send(.push(.checkButtons(slotId: card.id)))
    case .seeWhy, .seeAll, nil: navigation.send(.push(.controller(slotId: card.id)))
    }
}

@MainActor
func runControllerKeyAction(_ card: HomeControllerCardModel, navigation: NavigationStore) {
    switch card.commandSpec.keyAction {
    case .bind, .bindElsewhere, .tryAgain: navigation.send(.push(.controller(slotId: card.id)))
    case nil: break
    }
}

@MainActor
func runControllerCommand(
    _ command: CardCommandKind,
    card: HomeControllerCardModel,
    model: AppModel,
    navigation: NavigationStore,
    onUnbind: () -> Void
) {
    switch command {
    case .open, .seeWhy, .seeAll: navigation.send(.push(.controller(slotId: card.id)))
    case .allow: model.setSlotSwitch(.mic, on: true, slotId: card.id)
    case .useDirect: _ = model.pickInputPath(slotId: card.id, .direct)
    case .checkButtons: navigation.send(.push(.checkButtons(slotId: card.id)))
    case .bind, .bindElsewhere, .tryAgain, .configureBinding: navigation.send(.push(.controller(slotId: card.id)))
    case .unbind: onUnbind()
    default: break
    }
}

/// Executes D-71 Unbind: returns a confirmation dialog when live streaming,
/// or unbinds immediately with an Undo toast when not streaming.
@MainActor
func performControllerUnbind(
    _ card: HomeControllerCardModel,
    model: AppModel,
    notifications: DishNotificationCenter,
    words: L10n = .app
) -> UnbindConfirmation? {
    if card.isStreaming {
        return unbindConfirmation(slotId: card.id, controllerName: card.name, pcName: card.boundPcName, words: words)
    }
    let previousConnection = card.boundConnectionId
    model.unbind(slotId: card.id)
    if let previousConnection {
        let undo = DishNotification.Action(label: words.undo) {
            model.bind(slotId: card.id, connectionId: previousConnection)
        }
        notifications.info(title: words.unboundToast(card.name), action: undo, key: "unbind.\(card.id)")
    }
    return nil
}

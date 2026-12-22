// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

/// Command dispatcher for hardware-focused 340 pt Controller cards on `ControllersPage` (`C1`–`C15`, D-88).
@MainActor
func runControllerFix(_ card: HomeControllerCardModel, model: AppModel) {
    if card.commandSpec.canSwitchToDirect {
        _ = model.pickInputPath(slotId: card.id, .direct)
    }
}

@MainActor
func runControllerAction(_ card: HomeControllerCardModel, navigation: NavigationStore) {
    guard card.isConnected else { return }
    navigation.send(.push(.editBinding(slotId: card.id, preselectedConnectionId: nil)))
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
    case .open:
        navigation.send(.push(.controller(slotId: card.id)))
    case .switchToDirect:
        _ = model.pickInputPath(slotId: card.id, .direct)
    case .bind, .openBinding:
        navigation.send(.push(.editBinding(slotId: card.id, preselectedConnectionId: nil)))
    case .unbind:
        onUnbind()
    default:
        break
    }
}

/// Executes D-71 Unbind from a Controller card context menu: confirms when live
/// streaming, or unbinds immediately with an Undo toast when not streaming.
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
    if let previousConnection, card.isConnected {
        let undo = DishNotification.Action(label: words.undo) {
            model.bind(slotId: card.id, connectionId: previousConnection)
        }
        notifications.info(title: words.unboundToast(card.name), action: undo, key: "unbind.\(card.id)")
    }
    return nil
}

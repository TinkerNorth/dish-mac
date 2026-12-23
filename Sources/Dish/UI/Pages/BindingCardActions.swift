// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

@MainActor
func runBindingCommand(
    _ command: CardCommandKind,
    card: HomeBindingCardModel,
    model: AppModel,
    navigation: NavigationStore,
    onUnbind: () -> Void
) {
    switch command {
    case .tryAgain:
        model.retryBinding(slotId: card.id, connectionId: card.boundConnectionId)
    case .open, .editBinding, .bindElsewhere, .seeWhy, .seeAll:
        navigation.send(.push(.editBinding(slotId: card.id, preselectedConnectionId: nil)))
    case .pair:
        model.pairConnection(card.boundConnectionId)
    case .reconnect:
        model.reconnect(card.boundConnectionId)
    case .switchToDirect:
        _ = model.pickInputPath(slotId: card.id, .direct)
    case .allow:
        model.setSlotSwitch(.mic, on: true, slotId: card.id)
    case .unbind:
        onUnbind()
    default:
        break
    }
}

/// Executes D-71 Unbind on a Binding card: confirms when live streaming,
/// or unbinds immediately with an Undo toast when not streaming.
@MainActor
func performBindingUnbind(
    _ card: HomeBindingCardModel,
    model: AppModel,
    notifications: DishNotificationCenter,
    words: L10n = .app
) -> UnbindConfirmation? {
    if card.isStreaming {
        return unbindConfirmation(slotId: card.id, controllerName: card.name, pcName: card.boundPcName, words: words)
    }
    let previousConnection = card.boundConnectionId
    model.unbind(slotId: card.id)
    if !previousConnection.isEmpty, card.isConnected, card.commandSpec.primary != .tryAgain {
        let undo = DishNotification.Action(label: words.undo) {
            model.bind(slotId: card.id, connectionId: previousConnection)
        }
        notifications.info(title: words.unboundToast(card.name), action: undo, key: "unbind.\(card.id)")
    }
    return nil
}

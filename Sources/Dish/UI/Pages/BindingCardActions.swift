// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

@MainActor
func runBindingCommand(
    _ command: CardCommandKind,
    card: HomeBindingCardModel,
    controllers: ControllersStore,
    connections: ConnectionsStore,
    navigation: NavigationStore,
    onUnbind: () -> Void
) {
    switch command {
    case .tryAgain:
        controllers.retryBinding(slotId: card.id, connectionId: card.boundConnectionId)
    case .open, .editBinding, .bindElsewhere, .seeWhy, .seeAll:
        navigation.send(.push(.editBinding(slotId: card.id, preselectedConnectionId: nil)))
    case .pair:
        connections.pairConnection(card.boundConnectionId)
    case .reconnect:
        connections.reconnect(card.boundConnectionId)
    case .switchToDirect:
        _ = controllers.pickInputPath(slotId: card.id, .direct)
    case .allow:
        controllers.setSlotSwitch(.mic, on: true, slotId: card.id)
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
    controllers: ControllersStore,
    notifications: DishNotificationCenter,
    words: L10n = .app
) -> UnbindConfirmation? {
    if card.isStreaming {
        return unbindConfirmation(slotId: card.id, controllerName: card.name, pcName: card.boundPcName, words: words)
    }
    let previousConnection = card.boundConnectionId
    controllers.unbind(slotId: card.id)
    if !previousConnection.isEmpty, card.isConnected, card.commandSpec.primary != .tryAgain {
        let undo = DishNotification.Action(label: words.undo) {
            controllers.bind(slotId: card.id, connectionId: previousConnection)
        }
        notifications.info(title: words.unboundToast(card.name), action: undo, key: "unbind.\(card.id)")
    }
    return nil
}

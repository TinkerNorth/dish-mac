// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

/// Shared command dispatcher for unified 340 pt PC cards (`HomePage` + `ConnectionsPage`, D-84).
@MainActor
func runPcPrimaryAction(_ card: HomePcCardModel, model: AppModel, navigation: NavigationStore) {
    switch card.commandSpec.primary {
    case .pair, .pairAgain: model.pairConnection(card.id)
    case .connect, .reconnect, .reconnectNow, .tryAgain: model.reconnect(card.id)
    case .wakePc: model.wakePc(connectionId: card.id)
    case .cancel:
        model.cancelConnectionPairing(card.id)
        model.disconnect(card.id)
    case .howToUpdate, .updateDish: navigation.send(.select(.settings))
    case nil: break
    }
}

/// Dispatches macOS menu bar, context menu, and VoiceOver commands for a PC card.
@MainActor
func runPcCommand(
    _ command: CardCommandKind,
    card: HomePcCardModel,
    model: AppModel,
    navigation: NavigationStore,
    onForget: () -> Void
) {
    switch command {
    case .open: navigation.send(.push(.pcDetail(connectionId: card.id)))
    case .pair, .pairAgain: model.pairConnection(card.id)
    case .connect, .reconnect, .reconnectNow, .pcTryAgain: model.reconnect(card.id)
    case .wakePc: model.wakePc(connectionId: card.id)
    case .cancel:
        model.cancelConnectionPairing(card.id)
        model.disconnect(card.id)
    case .disconnect: model.disconnect(card.id)
    case .howToUpdate, .updateDish: navigation.send(.select(.settings))
    case .forget: onForget()
    default: break
    }
}

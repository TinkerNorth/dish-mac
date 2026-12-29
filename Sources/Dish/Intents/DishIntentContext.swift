// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import DishCore
import DishEngine
import Foundation

/// `@MainActor`-isolated bridge registered once via `AppDependencyManager.shared`
/// so `AppIntents` reach `AppContainer` and window navigation with zero mutable
/// statics and zero `@unchecked Sendable`.
@MainActor
final class DishIntentContext {
    private weak var container: AppContainer?
    private var showRequest: @MainActor (ExternalRequest) -> Void

    init(container: AppContainer, show: @escaping @MainActor (ExternalRequest) -> Void) {
        self.container = container
        showRequest = show
    }

    func updateShow(_ show: @escaping @MainActor (ExternalRequest) -> Void) {
        showRequest = show
    }

    func statusSummary(words: L10n = .app) -> String {
        guard let container else { return words.noConnectionsYet }
        return intentStatusSummary(
            connections: container.connections.connections,
            slots: container.controllers.slots,
            words: words
        )
    }

    func stopStreaming(words: L10n = .app) -> String {
        guard let container, container.hasLiveStream else { return words.intentNothingStreaming }
        container.stopAllStreaming()
        return words.intentStoppedStreaming
    }

    func pairedPcs() -> [PairedPcEntity] {
        guard let container else { return [] }
        return container.connections.connections.map { conn in
            PairedPcEntity(
                id: conn.id,
                name: connectionTitle(conn),
                address: conn.address,
                isMoonlight: conn.kind == .moonlight
            )
        }
    }

    func connectPc(id: String, fallbackName: String, words: L10n = .app) -> String {
        guard let container, let match = container.connections.connections.first(where: { $0.id == id }) else {
            return words.intentPcNotFound(fallbackName)
        }
        container.connections.reconnect(match.id)
        return words.intentConnectingPc(connectionTitle(match))
    }

    func toggleMic(words: L10n = .app) -> String {
        guard let container else { return words.intentNoMicArmed }
        switch container.controllers.micIndicator {
        case .hidden:
            return words.intentNoMicArmed
        case .live:
            container.controllers.toggleAllMics()
            return words.intentMicMuted
        case .muted:
            container.controllers.toggleAllMics()
            return words.intentMicLive
        }
    }

    func openPlace(_ place: DishPlaceEntity, words: L10n = .app) -> String {
        let request = place.externalRequest
        showRequest(request)
        return words.intentOpenedPlace(place.localizedTitle(words: words))
    }
}

/// Pure status summary formatter shared by `GetDishStatusIntent` and unit tests.
func intentStatusSummary(
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    words: L10n = .app
) -> String {
    let headline = dashboardStatusText(connections, words: words)
    let summary = dashboardSummaryText(connections, words: words)
    let boundCount = slots.filter { $0.boundConnectionId != nil }.count
    if boundCount > 0 {
        return "\(headline) · \(summary) · \(words.nPads(boundCount))"
    }
    return "\(headline) · \(summary)"
}

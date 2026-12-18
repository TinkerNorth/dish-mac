// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import DishCore
import DishEngine
import Foundation

/// `@MainActor`-isolated bridge registered once via `AppDependencyManager.shared`
/// so `AppIntents` reach `AppModel` and window navigation with zero mutable
/// statics and zero `@unchecked Sendable`.
@MainActor
final class DishIntentContext {
    private weak var model: AppModel?
    private var showRequest: @MainActor (ExternalRequest) -> Void

    init(model: AppModel, show: @escaping @MainActor (ExternalRequest) -> Void) {
        self.model = model
        showRequest = show
    }

    func updateShow(_ show: @escaping @MainActor (ExternalRequest) -> Void) {
        showRequest = show
    }

    func statusSummary(words: L10n = .app) -> String {
        guard let model else { return words.noConnectionsYet }
        return intentStatusSummary(
            connections: model.connections,
            slots: model.slots,
            words: words
        )
    }

    func stopStreaming(words: L10n = .app) -> String {
        guard let model, model.hasLiveStream else { return words.intentNothingStreaming }
        model.stopAllStreaming()
        return words.intentStoppedStreaming
    }

    func pairedPcs() -> [PairedPcEntity] {
        guard let model else { return [] }
        return model.connections.map { conn in
            PairedPcEntity(
                id: conn.id,
                name: connectionTitle(conn),
                address: conn.address,
                isMoonlight: conn.kind == .moonlight
            )
        }
    }

    func connectPc(id: String, fallbackName: String, words: L10n = .app) -> String {
        guard let model, let match = model.connections.first(where: { $0.id == id }) else {
            return words.intentPcNotFound(fallbackName)
        }
        model.reconnect(match.id)
        return words.intentConnectingPc(connectionTitle(match))
    }

    func toggleMic(words: L10n = .app) -> String {
        guard let model else { return words.intentNoMicArmed }
        switch model.micIndicator {
        case .hidden:
            return words.intentNoMicArmed
        case .live:
            model.toggleAllMics()
            return words.intentMicMuted
        case .muted:
            model.toggleAllMics()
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

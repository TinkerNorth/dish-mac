// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation

/// One binding apply's ears and clock: the host's words merged into one
/// stream, and the budget the desktops give the REST bind. `end` stops both,
/// so an ended run hears nothing more.
@MainActor
final class BindingApplyWatch {

    /// The desktops' budget for the REST bind.
    static let restBudgetSeconds: TimeInterval = 8

    private let ticker: any MainActorTicker
    private var listening: AnyCancellable?
    private var budget: (any TickerHandle)?

    init(ticker: any MainActorTicker) {
        self.ticker = ticker
    }

    func begin(sources: [AnyPublisher<ApplyEvent, Never>], onEvent: @escaping (ApplyEvent) -> Void) {
        end()
        listening = Publishers.MergeMany(sources).sink(receiveValue: onEvent)
        budget = ticker.scheduleOnce(after: Self.restBudgetSeconds) { onEvent(.budgetSpent) }
    }

    func end() {
        listening?.cancel()
        listening = nil
        budget?.cancel()
        budget = nil
    }
}

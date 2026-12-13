// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import Foundation
import Observation

/// One value purely derived from one to four upstream publishers. The
/// transform runs once at construction (the upstreams replay their current
/// value) and again on every upstream change; equal results are dropped, so a
/// consumer never sees a stale initial value or a no-op emit. Keep the
/// transform a free function so it is testable on its own.
@MainActor
@Observable
public final class Composer<Output: Equatable> {
    public private(set) var state: Output
    @ObservationIgnored private let stateSubject: CurrentValueSubject<Output, Never>
    @ObservationIgnored private var subscription: AnyCancellable?

    public var statePublisher: AnyPublisher<Output, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    public init<A>(
        _ first: some Publisher<A, Never>,
        initial: Output,
        transform: @escaping (A) -> Output
    ) {
        state = initial
        stateSubject = CurrentValueSubject(initial)
        subscription = first.map(transform).sink { [weak self] next in self?.adopt(next) }
    }

    public init<A, B>(
        _ first: some Publisher<A, Never>,
        _ second: some Publisher<B, Never>,
        initial: Output,
        transform: @escaping (A, B) -> Output
    ) {
        state = initial
        stateSubject = CurrentValueSubject(initial)
        subscription = Publishers.CombineLatest(first, second)
            .map(transform)
            .sink { [weak self] next in self?.adopt(next) }
    }

    public init<A, B, C>(
        _ first: some Publisher<A, Never>,
        _ second: some Publisher<B, Never>,
        _ third: some Publisher<C, Never>,
        initial: Output,
        transform: @escaping (A, B, C) -> Output
    ) {
        state = initial
        stateSubject = CurrentValueSubject(initial)
        subscription = Publishers.CombineLatest3(first, second, third)
            .map(transform)
            .sink { [weak self] next in self?.adopt(next) }
    }

    public init<A, B, C, D>(
        _ first: some Publisher<A, Never>,
        _ second: some Publisher<B, Never>,
        _ third: some Publisher<C, Never>,
        _ fourth: some Publisher<D, Never>,
        initial: Output,
        transform: @escaping (A, B, C, D) -> Output
    ) {
        state = initial
        stateSubject = CurrentValueSubject(initial)
        subscription = Publishers.CombineLatest4(first, second, third, fourth)
            .map(transform)
            .sink { [weak self] next in self?.adopt(next) }
    }

    private func adopt(_ next: Output) {
        guard next != state else { return }
        state = next
        stateSubject.send(next)
    }
}

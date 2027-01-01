// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One request over one connection to a host, finished exactly once: by the
// reply, the close, the budget, cancellation or a failure. Moonlight's plain
// HTTP, its mutual TLS and its RTSP differ only in what they send and in how
// they read the answer, so that is all each of them brings.

import Foundation
import Network

final class HostExchange<Reply: Sendable>: Sendable {
    enum Reading {
        /// More may come.
        case incomplete
        case done(Reply)
    }

    struct Script: Sendable {
        let request: Data
        /// The most a host may send.
        let maxBytes: Int
        let read: @Sendable (_ received: Data, _ closed: Bool) -> Reading
        let noAnswer: Reply
        let tooLong: Reply
    }

    private typealias Finish = @Sendable (Reply) -> Void
    private typealias Ended = (finish: Finish?, budget: (any DispatchSourceTimer)?)

    private struct Progress: Sendable {
        var finish: Finish?
        var budget: (any DispatchSourceTimer)?
        var ended = false
        var received = Data()
    }

    private let script: Script
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let progress = TrackedLock(Progress(), "host.exchange")

    private init(_ script: Script, over connection: NWConnection, on queue: DispatchQueue) {
        self.script = script
        self.connection = connection
        self.queue = queue
    }

    deinit {
        progress.withLock { $0.budget?.cancel() }
    }

    /// `budget` seconds from here to the last byte of the answer.
    static func run(_ script: Script, over connection: NWConnection, budget: TimeInterval, on queue: DispatchQueue) async -> Reply {
        let exchange = HostExchange(script, over: connection, on: queue)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                exchange.start(budget: budget) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            exchange.end(with: script.noAnswer)
        }
    }

    private func start(budget: TimeInterval, _ finish: @escaping Finish) {
        let alreadyEnded = progress.withLock { state -> Bool in
            guard !state.ended else { return true }
            state.finish = finish
            state.budget = makeOneShotTimer(deadline: .now() + budget, on: queue) { [weak self] in
                guard let self else { return }
                end(with: script.noAnswer)
            }
            return false
        }
        if alreadyEnded {
            finish(script.noAnswer)
            return
        }
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let sent = NWConnection.SendCompletion.contentProcessed { [weak self] error in
                guard let self, error != nil else { return }
                end(with: script.noAnswer)
            }
            connection.send(content: script.request, completion: sent)
            receive()
        case .failed, .cancelled, .waiting:
            // Waiting is where a refused or unroutable connect parks until the
            // network changes; for a host the user named, that is the failure.
            end(with: script.noAnswer)
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, closed, error in
            guard let self else { return }
            switch take(data ?? Data(), closed: closed, failed: error != nil) {
            case let .done(reply): end(with: reply)
            case .incomplete where closed: end(with: script.noAnswer)
            case .incomplete: receive()
            }
        }
    }

    private func take(_ data: Data, closed: Bool, failed: Bool) -> Reading {
        guard !failed else { return .done(script.noAnswer) }
        return progress.withLock { state in
            guard state.received.count + data.count <= script.maxBytes else { return .done(script.tooLong) }
            state.received.append(data)
            return script.read(state.received, closed)
        }
    }

    private func end(with reply: Reply) {
        let first = progress.withLock { state -> Ended? in
            guard !state.ended else { return nil }
            state.ended = true
            let ended = (state.finish, state.budget)
            (state.finish, state.budget) = (nil, nil)
            return ended
        }
        guard let first else { return }
        first.budget?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        first.finish?(reply)
    }
}

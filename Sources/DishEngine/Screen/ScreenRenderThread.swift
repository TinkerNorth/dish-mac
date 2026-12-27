// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Dedicated off-main RT presentation thread (`ThreadRole.videoRender` +
// `THREAD_TIME_CONSTRAINT_POLICY`) woken immediately by `ScreenFrameMailbox`
// without touching the `.main` RunLoop.

import DishAtomics
import Foundation

/// Runs a Metal presentation loop on a dedicated time-constrained thread woken
/// directly when a decoded frame, cursor update, or resize arrives.
/// All thread-owned rendering resources are constructed inside `setup` and
/// destroyed inside `teardown` on the RT thread itself (zero cross-thread
/// mutable state and zero locks).
package final class ScreenRenderThread: Sendable {

    private let running = AtomicBool(false)
    private let wakeSem = DispatchSemaphore(value: 0)
    private let stopped = DispatchGroup()
    private let periodNsWord = AtomicWord.allocatePadded(8_333_333)

    package init(refreshHz: Int = 120) {
        updateRefreshRate(refreshHz)
    }

    deinit {
        stop()
        periodNsWord.deallocatePadded()
    }

    package func updateRefreshRate(_ refreshHz: Int) {
        let clamped = max(60, min(240, refreshHz))
        periodNsWord.store(Int64(1_000_000_000 / clamped))
    }

    /// Launch the RT render loop with thread-local `State` created on the RT thread.
    package func start<State>(
        setup: @escaping @Sendable () -> State,
        tick: @escaping @Sendable (inout State) -> Void,
        teardown: @escaping @Sendable (inout State) -> Void
    ) {
        guard !running.getAndSet(true) else { return }
        let group = stopped
        group.enter()
        let thread = Thread { [self] in
            defer { group.leave() }
            ThreadRole.videoRender.enterThread()
            let initialPeriod = UInt64(max(4_000_000, periodNsWord.load()))
            _ = ThreadRole.enterTimeConstraint(periodNs: initialPeriod, computationCapNs: 3_000_000)
            var state = setup()
            while running.get() {
                autoreleasepool {
                    tick(&state)
                }
                guard running.get() else { break }
                _ = wakeSem.wait(timeout: .now() + .milliseconds(33))
            }
            autoreleasepool {
                teardown(&state)
            }
        }
        thread.name = "dish.screen.videoRender"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    package func wake() {
        guard running.get() else { return }
        wakeSem.signal()
    }

    package func stop() {
        guard running.getAndSet(false) else { return }
        wakeSem.signal()
        _ = stopped.wait(timeout: .now() + 1.0)
    }
}

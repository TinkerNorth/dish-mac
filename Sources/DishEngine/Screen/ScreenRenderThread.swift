// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Dedicated off-main RT presentation thread (`ThreadRole.videoRender` +
// `THREAD_TIME_CONSTRAINT_POLICY`) woken immediately by `ScreenFrameMailbox`
// without touching the `.main` RunLoop, with coalesced Dekker semaphore wakes.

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
    private let wakePending = AtomicWord.allocatePadded(0)
    private let wakeSignalsWord = AtomicWord.allocatePadded(0)
    private let stopped = DispatchGroup()
    private let periodNsWord = AtomicWord.allocatePadded(8_333_333)

    package init(refreshHz: Int = 120) {
        updateRefreshRate(refreshHz)
    }

    deinit {
        stop()
        wakePending.deallocatePadded()
        wakeSignalsWord.deallocatePadded()
        periodNsWord.deallocatePadded()
    }

    /// Count of underlying semaphore signals emitted (used to verify wake coalescing).
    var wakeSignalCount: Int64 {
        wakeSignalsWord.load()
    }

    package func updateRefreshRate(_ refreshHz: Int) {
        let clamped = max(30, min(480, refreshHz))
        let nextPeriod = Int64(1_000_000_000 / clamped)
        if periodNsWord.exchange(nextPeriod) != nextPeriod {
            wake()
        }
    }

    /// Launch the RT render loop with thread-local `State` created on the RT thread.
    package func start<State>(
        setup: @escaping @Sendable () -> State,
        tick: @escaping @Sendable (inout State) -> Void,
        teardown: @escaping @Sendable (inout State) -> Void
    ) {
        guard !running.getAndSet(true) else { return }
        wakePending.store(0)
        let group = stopped
        group.enter()
        let thread = Thread { [self] in
            defer { group.leave() }
            ThreadRole.videoRender.enterThread()
            var appliedPeriodNs = UInt64(max(2_000_000, periodNsWord.load()))
            _ = ThreadRole.enterTimeConstraint(
                periodNs: appliedPeriodNs,
                computationCapNs: min(3_000_000, appliedPeriodNs / 2)
            )
            var state = setup()
            while running.get() {
                let targetPeriodNs = UInt64(max(2_000_000, periodNsWord.load()))
                if targetPeriodNs != appliedPeriodNs {
                    appliedPeriodNs = targetPeriodNs
                    _ = ThreadRole.enterTimeConstraint(
                        periodNs: appliedPeriodNs,
                        computationCapNs: min(3_000_000, appliedPeriodNs / 2)
                    )
                }
                // Seq-cst clear before `tick(&state)` pairs with `wakePending.exchange(1)`
                // in `wake()` so no producer publication is ever missed.
                wakePending.store(0)
                autoreleasepool {
                    tick(&state)
                }
                guard running.get() else { break }
                if wakePending.load() != 0 {
                    _ = wakeSem.wait(timeout: .now())
                    continue
                }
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

    /// Coalesced wake: signals `wakeSem` only on a `0 -> 1` transition of
    /// `wakePending` so bursty frame + cursor + resize events never cause
    /// an uncoalesced semaphore spin-storm on the RT thread.
    package func wake() {
        guard running.get() else { return }
        if wakePending.exchange(1) == 0 {
            wakeSignalsWord.fetchAddRelaxed(1)
            wakeSem.signal()
        }
    }

    package func stop() {
        guard running.getAndSet(false) else { return }
        _ = wakePending.exchange(1)
        wakeSem.signal()
        _ = stopped.wait(timeout: .now() + 1.0)
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation

/// The keep-awake chain, built once by `AppContainer`: the streaming count and
/// the pad activity composed with the preference into the `WakeState` the
/// inhibitor follows. Nothing here is started; the owner starts it.
@MainActor
final class WakePipeline {

    /// Bound slots whose connection streams.
    let streamingCount: Composer<Int>
    /// Whether a pad was used inside the keep-awake window.
    let activity: ControllerActivitySource
    /// How far the machine is held awake, from the count, the activity and
    /// the preferences.
    let wakeState: Composer<WakeState>
    /// The side effect that follows `wakeState`.
    let wake: WakeStateController
    private var activityGate: AnyCancellable?

    init(
        hub: ConnectionHub,
        processor: GamepadInputProcessor,
        keepAwake: KeepAwakePreferenceStore,
        inhibitor: WakeInhibitor,
        ticker: any MainActorTicker,
        now: @escaping () -> Int64 = uptimeMs
    ) {
        let streamingCount = Composer(hub.bindingsPublisher, hub.connectionsPublisher, initial: 0, transform: streamingSlotCount)
        let activity = ControllerActivitySource(
            lastInputMs: { Int64(processor.lastInputMs.get()) },
            timeoutMs: { Int64(keepAwake.state.idleTimeoutMinutes) * 60000 },
            now: now,
            ticker: ticker
        )
        let wakeState = Composer(
            streamingCount.statePublisher,
            activity.statePublisher,
            keepAwake.statePublisher,
            initial: WakeState(),
            transform: deriveWakeState
        )
        self.streamingCount = streamingCount
        self.activity = activity
        self.wakeState = wakeState
        wake = WakeStateController(upstream: wakeState.statePublisher, inhibitor: inhibitor)
    }

    /// Gates the 1 Hz activity timer strictly to `streamingCount > 0` so idle
    /// sessions incur zero timer wakeups, and starts the wake inhibitor.
    func start() {
        activityGate = streamingCount.statePublisher
            .map { $0 > 0 }
            .removeDuplicates()
            .sink { [weak self] streaming in
                guard let self else { return }
                if streaming {
                    activity.start()
                } else {
                    activity.stop()
                }
            }
        wake.start()
    }

    func stop() {
        activityGate?.cancel()
        activityGate = nil
        activity.stop()
        wake.stop()
    }
}

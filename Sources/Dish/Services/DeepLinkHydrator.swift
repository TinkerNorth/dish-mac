// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishEngine
import Foundation

/// Holds the active cold-launch deep-link hydration task so a newer deep link
/// cleanly cancels any in-flight wait.
@MainActor
final class DeepLinkHydrationBox {
    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
    }

    func replace(_ next: Task<Void, Never>) {
        task?.cancel()
        task = next
    }
}

/// Waits briefly on cold launch if a `dish://controllers/<id>` deep link arrives
/// before initial HID / GameController slot enumeration has landed.
/// Returns immediately if `targetSlotId` is already present or any slot has
/// already been enumerated.
@MainActor
func awaitSlotHydrationIfNeeded(
    targetSlotId: String,
    currentSlots: @MainActor () -> [ControllerSlot],
    slotsPublisher: AnyPublisher<[ControllerSlot], Never>,
    timeoutNanoseconds: UInt64 = 500_000_000
) async {
    let existing = currentSlots()
    if existing.contains(where: { $0.id == targetSlotId }) || !existing.isEmpty {
        return
    }
    let waiter = SlotHydrationWaiter()
    await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiter.start(
                targetSlotId: targetSlotId,
                slotsPublisher: slotsPublisher,
                timeoutNanoseconds: timeoutNanoseconds,
                continuation: continuation
            )
        }
    } onCancel: {
        Task { @MainActor in
            waiter.cancel()
        }
    }
}

@MainActor
private final class SlotHydrationWaiter {
    private var cancellable: AnyCancellable?
    private var timeoutTask: Task<Void, Never>?
    private var continuation: CheckedContinuation<Void, Never>?

    func start(
        targetSlotId: String,
        slotsPublisher: AnyPublisher<[ControllerSlot], Never>,
        timeoutNanoseconds: UInt64,
        continuation: CheckedContinuation<Void, Never>
    ) {
        self.continuation = continuation
        cancellable = slotsPublisher.sink { [weak self] slots in
            if slots.contains(where: { $0.id == targetSlotId }) || !slots.isEmpty {
                self?.finish()
            }
        }
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            self?.finish()
        }
    }

    func cancel() {
        finish()
    }

    private func finish() {
        cancellable?.cancel()
        cancellable = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

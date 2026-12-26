// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Dedicated IOPMAssertion display-sleep hold for the D-94 Play window:
// - Held ONLY while the Play window is visible, not minimized, and receiving
//   changing pictures.
// - Lapses after 10 minutes of still picture and re-engages on the next change.
// - NEVER held for sound alone (separate from controller keep-awake).

import DishCore
import Foundation

/// Evaluates and enforces the D-94 display-sleep hold for the Play window.
@MainActor
final class ScreenDisplayWakeController {

    static let reason = "Dish is showing a PC screen"

    private let inhibitor: any WakeInhibitor
    private let now: () -> Date

    private(set) var windowVisible = false
    private(set) var windowMiniaturized = false
    private(set) var receivingPicture = false
    private(set) var lastChangedFrameAt: Date?

    init(
        inhibitor: any WakeInhibitor = IOKitWakeInhibitor(),
        now: @escaping () -> Date = Date.init
    ) {
        self.inhibitor = inhibitor
        self.now = now
    }

    var isHoldingDisplayAwake: Bool {
        inhibitor.held == .systemAndDisplay
    }

    func setWindowState(visible: Bool, miniaturized: Bool) {
        windowVisible = visible
        windowMiniaturized = miniaturized
        evaluate()
    }

    func setReceivingPicture(_ active: Bool) {
        if active, !receivingPicture {
            lastChangedFrameAt = now()
        } else if !active {
            lastChangedFrameAt = nil
        }
        receivingPicture = active
        evaluate()
    }

    func noteFrameChanged() {
        lastChangedFrameAt = now()
        evaluate()
    }

    /// Re-evaluate the 10-minute still-picture lapse (called on 1 Hz tick).
    func evaluate() {
        guard windowVisible, !windowMiniaturized, receivingPicture, let changedAt = lastChangedFrameAt else {
            inhibitor.release()
            return
        }
        let elapsed = now().timeIntervalSince(changedAt)
        if elapsed < ScreenMediaConstants.stillPictureWakeLapseSeconds {
            inhibitor.hold(.systemAndDisplay, reason: Self.reason)
        } else {
            inhibitor.release()
        }
    }

    func release() {
        windowVisible = false
        windowMiniaturized = false
        receivingPicture = false
        lastChangedFrameAt = nil
        inhibitor.release()
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension L10n {

    // MARK: - The touchpad picker

    var pad: String {
        catalog.text("Touchpad")
    }

    var trackpads: String {
        catalog.text("Trackpads")
    }

    var touchpadMovesTheMouse: String {
        catalog.text("The touchpad moves the host’s mouse; the pad’s click is the left button.")
    }

    var rightTrackpadIsTheRightStick: String {
        catalog.text("The right trackpad is the right stick.")
    }
}

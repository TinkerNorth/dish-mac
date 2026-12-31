// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import Foundation
import GameController
import XCTest
@testable import DishEngine

extension HostHardware {
    /// No hardware but what the test hands in.
    static func only(_ handIn: (inout HostHardware) -> Void) -> HostHardware {
        var hardware = none
        handIn(&hardware)
        return hardware
    }
}

@MainActor
extension XCTestCase {
    /// The controller bridge with the test's own pads, and news and a battery of nobody's.
    func controllerInput(
        connected: [GCController] = [],
        news: NotificationCenter = NotificationCenter(),
        paths: InputPaths? = nil,
        categoryOf: @escaping (GCController) -> String = { $0.productCategory },
        hostBattery: @escaping @Sendable () -> PadBattery = { HostBattery.reading(from: nil) }
    ) -> GameControllerInput {
        GameControllerInput(
            connected: connected,
            news: news,
            paths: paths ?? inertPaths(),
            categoryOf: categoryOf,
            hostBattery: hostBattery,
            ticker: ManualTicker()
        )
    }
}

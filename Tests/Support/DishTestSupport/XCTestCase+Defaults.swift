// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest

public extension XCTestCase {
    /// Settings of this test's own, gone when it ends.
    func makeDefaults() -> UserDefaults {
        let scratch = ScratchDefaults()
        let file = scratch.file
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return scratch.defaults
    }
}

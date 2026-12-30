// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest

extension XCTestCase {
    /// Settings of this test's own, gone when it ends.
    func makeDefaults() -> UserDefaults {
        let scratch = ScratchDefaults()
        let folder = scratch.folder
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return scratch.defaults
    }
}

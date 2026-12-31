// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// True as soon as `condition` holds, false when it still does not after `timeout` seconds. It asks on the caller's
/// actor. The default is long, since only a test that fails waits for it; a wait for what must not happen names its own.
public nonisolated(nonsending) func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let start = ContinuousClock.now
    while !condition() {
        guard ContinuousClock.now - start < .seconds(timeout) else { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

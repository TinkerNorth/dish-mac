// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import os

/// Zero-overhead `OSSignposter` intervals for Instruments profiling of startup
/// phases, `ConnectionHub.rebuild`, and SwiftUI card-grid mapper passes.
/// When no profiler is attached, `OSSignposter` emits nothing.
package enum PerfSignposts {
    private static let signposter = OSSignposter(subsystem: "com.tinkernorth.dish", category: "performance")

    @discardableResult
    package static func withInterval<T>(_ name: StaticString, body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try body()
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Settings of a test's own: a preferences domain like the app's, so a test reads back what macOS
/// would hand the app. Each test target's `makeDefaults()` makes one and removes its file when its
/// test ends; nothing else in the tests makes any (`TestIsolationTests`).
///
/// The domain's name is a path, which is where macOS then keeps it. One named like an app's is a file
/// in `~/Library/Preferences` for good: the preferences daemon writes it again after its removal.
public struct ScratchDefaults {
    public let defaults: UserDefaults
    public let file: URL

    public init() {
        let domain = ScratchFolder.fresh()
        guard let defaults = UserDefaults(suiteName: domain.path) else { preconditionFailure("no preferences at \(domain.path)") }
        self.defaults = defaults
        file = domain.appendingPathExtension("plist")
    }
}

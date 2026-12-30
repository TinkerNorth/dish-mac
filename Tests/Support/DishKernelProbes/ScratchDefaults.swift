// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Settings of a test's own: a preferences domain like the app's, so a test reads back what macOS
/// would hand the app, in a folder of its own. Each test target's `makeDefaults()` makes one and
/// removes the folder when its test ends; nothing else in the tests makes any (`TestIsolationTests`).
///
/// The domain's name is a path, which is where macOS then keeps it. One named like an app's is a file
/// in `~/Library/Preferences` for good: the preferences daemon writes it again after its removal.
public struct ScratchDefaults {
    public let defaults: UserDefaults
    public let folder: URL

    public init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dish-test-\(UUID().uuidString)", isDirectory: true)
        let domain = folder.appendingPathComponent("defaults").path
        let made: Void? = try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard made != nil, let defaults = UserDefaults(suiteName: domain) else { preconditionFailure("no preferences at \(domain)") }
        self.defaults = defaults
    }
}

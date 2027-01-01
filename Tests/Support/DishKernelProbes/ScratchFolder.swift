// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The one folder a test process keeps its files in, gone when the process ends. A test takes its own
/// file away when it is done, but what it left running may write the file once more.
public enum ScratchFolder {
    private static let url: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dish-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: ScratchFolder.url) }
        return folder
    }()

    /// A place in it that nobody has used.
    public static func fresh(_ suffix: String = "") -> URL {
        url.appendingPathComponent(UUID().uuidString + suffix)
    }
}

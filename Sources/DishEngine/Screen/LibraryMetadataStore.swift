// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Offline D-104 game library metadata cache persisted outside `@MainActor`
// in `Application Support/TinkerNorth/Dish/library-metadata.json`.

import DishCore
import Foundation

/// Thread-safe actor persisting per-PC `ScreenApp` catalogs offline so Library
/// renders immediately on launch and while a PC is asleep (D-104).
package actor LibraryMetadataStore {
    package static let maxAppsPerPc = 1000

    private let fileURL: URL
    private var cache: [String: [ScreenApp]]?
    private(set) var backingUnreadable = false

    package init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The one in this user's Application Support.
    static func live() -> LibraryMetadataStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return LibraryMetadataStore(
            fileURL: support
                .appendingPathComponent("TinkerNorth", isDirectory: true)
                .appendingPathComponent("Dish", isDirectory: true)
                .appendingPathComponent("library-metadata.json", isDirectory: false)
        )
    }

    /// Loads the full offline catalog dictionary from disk once (or returns in-memory cache).
    /// On permission/IO/JSON error, marks `backingUnreadable` so subsequent saves never
    /// overwrite the unreadable file (`X-15`).
    package func loadAll() -> [String: [ScreenApp]] {
        if let cache {
            return cache
        }
        switch PersistedJsonStore.loadFile([String: [ScreenApp]].self, from: fileURL) {
        case .absent:
            backingUnreadable = false
            cache = [:]
            return [:]
        case let .loaded(decoded):
            backingUnreadable = false
            cache = decoded
            return decoded
        case .unreadable:
            backingUnreadable = true
            cache = [:]
            return [:]
        }
    }

    /// Returns cached offline apps for one PC.
    package func apps(for connectionId: String) -> [ScreenApp]? {
        loadAll()[connectionId]
    }

    /// Persists a PC's catalog offline, capped to `maxAppsPerPc` and stripped of
    /// transient runtime flags (`running`, `closing`, `closeState`, `stillRunning`).
    package func save(_ apps: [ScreenApp], for connectionId: String) {
        var all = loadAll()
        let sanitized = apps.prefix(Self.maxAppsPerPc).map { app -> ScreenApp in
            var copy = app
            copy.running = false
            copy.closing = false
            copy.closeState = .none
            copy.stillRunning = false
            return copy
        }
        all[connectionId] = sanitized
        cache = all
        persist(all)
    }

    /// Evicts a forgotten PC's offline catalog from disk and memory.
    package func remove(connectionId: String) {
        var all = loadAll()
        guard all.removeValue(forKey: connectionId) != nil else { return }
        cache = all
        persist(all)
    }

    /// Moves a PC's offline catalog when its connection id changes, without
    /// overwriting a catalog already cached under `newId`.
    package func migrate(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        var all = loadAll()
        guard let oldApps = all.removeValue(forKey: oldId) else { return }
        if all[newId] == nil {
            all[newId] = oldApps
        }
        cache = all
        persist(all)
    }

    private func persist(_ all: [String: [ScreenApp]]) {
        guard !backingUnreadable else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// M-09 & M-17 tests: offline LibraryMetadataStore actor persistence, transient flag
// stripping, 1,000-app cap, host eviction, and write-through ConnectionStore screen grants cache.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class LibraryMetadataStoreTests: XCTestCase {

    func testSaveLoadStripsTransientFlagsCapsAt1000AndEvictsHost() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dish-lib-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("library-metadata.json")

        let writer = LibraryMetadataStore(fileURL: fileURL)
        let input = (0 ..< 1050).map { idx in
            ScreenApp(
                id: "game-\(idx)",
                kind: .game,
                name: "Game \(idx)",
                running: idx == 0,
                closing: idx == 1,
                closeState: idx == 1 ? .closing : ScreenCloseState.none,
                stillRunning: idx == 2
            )
        }
        await writer.save(input, for: "mid:den")

        let reader = LibraryMetadataStore(fileURL: fileURL)
        let loadedApps = await reader.apps(for: "mid:den")
        let loaded = try XCTUnwrap(loadedApps)
        XCTAssertEqual(loaded.count, LibraryMetadataStore.maxAppsPerPc)
        XCTAssertFalse(loaded[0].running, "Transient running flag must be stripped offline")
        XCTAssertFalse(loaded[1].closing, "Transient closing flag must be stripped offline")
        XCTAssertEqual(loaded[1].closeState, .none)
        XCTAssertFalse(loaded[2].stillRunning)

        await reader.remove(connectionId: "mid:den")
        let evicted = await LibraryMetadataStore(fileURL: fileURL).apps(for: "mid:den")
        XCTAssertNil(evicted)
    }

    func testConnectionStoreAllScreenGrantsUsesWriteThroughCache() throws {
        let suite = "ScreenGrantsCacheTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let grant = RememberedScreenGrant(granted: true, apps: [ScreenApp(id: "desktop", kind: .desktop, name: "Desktop")])
        store.setScreenGrant(grant, for: "mid:den")
        XCTAssertEqual(store.allScreenGrants()["mid:den"], grant)

        // Mutating UserDefaults externally should not cause re-decode when write-through cache is warm.
        defaults.removeObject(forKey: "wifi_screen_grants_v1")
        XCTAssertEqual(store.allScreenGrants()["mid:den"], grant)

        store.forgetScreenGrant(for: "mid:den")
        XCTAssertNil(store.allScreenGrants()["mid:den"])
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class AppLibraryMappersTests: XCTestCase {

    func testGroupsRunningLaunchersAndGamesAndFiltersBySearchQuery() {
        let connection = ConnectionSummary(
            id: "mid:den",
            name: "Den PC",
            address: "192.168.1.20",
            live: .connected,
            boundSlotId: nil
        )
        let apps = [
            ScreenApp(id: "desktop", kind: .desktop, name: "Desktop"),
            ScreenApp(id: "steam", kind: .steamBigPicture, name: "Steam Big Picture"),
            ScreenApp(id: "hades", kind: .game, name: "Hades II", running: true),
            ScreenApp(id: "celeste", kind: .game, name: "Celeste")
        ]

        let all = appLibraryPageState(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            snapshotApps: [],
            moonlightApps: [],
            searchQuery: ""
        )
        XCTAssertEqual(all.pcName, "Den PC")
        XCTAssertNil(all.emptyTitle)
        XCTAssertEqual(all.sections.map(\.id), ["recent", "launchers", "games"])
        XCTAssertEqual(all.sections[0].tiles.map(\.id), ["hades"])
        XCTAssertEqual(all.sections[1].tiles.map(\.id), ["desktop", "steam"])
        XCTAssertEqual(all.sections[2].tiles.map(\.id), ["hades", "celeste"])

        let filtered = appLibraryPageState(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            snapshotApps: [],
            moonlightApps: [],
            searchQuery: "cel"
        )
        XCTAssertEqual(filtered.sections.map(\.id), ["games"])
        XCTAssertEqual(filtered.sections[0].tiles.map(\.id), ["celeste"])
    }

    func testEmptySearchQueryReturnsEmptyStateTitle() {
        let connection = ConnectionSummary(id: "mid:den", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let empty = appLibraryPageState(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: [ScreenApp(id: "celeste", kind: .game, name: "Celeste")],
            snapshotApps: [],
            moonlightApps: [],
            searchQuery: "no-such-game"
        )
        XCTAssertTrue(empty.sections.isEmpty)
        XCTAssertEqual(empty.emptyTitle, "No matching apps")
    }

    func testFallsBackToMoonlightAppsAndDefaultDesktopTile() {
        let connection = ConnectionSummary(
            id: "moonlight:apollo-1",
            name: "Loft PC",
            address: "192.168.1.21",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight,
            vendor: .apollo
        )
        let state = appLibraryPageState(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: [],
            snapshotApps: [],
            moonlightApps: [
                MoonlightApp(id: "1", title: "Desktop"),
                MoonlightApp(id: "2", title: "Balatro")
            ],
            searchQuery: ""
        )
        XCTAssertEqual(state.sections.map(\.id), ["launchers", "games"])
        XCTAssertEqual(state.sections[0].tiles.map(\.name), ["Desktop"])
        XCTAssertEqual(state.sections[1].tiles.map(\.name), ["Balatro"])
    }
}

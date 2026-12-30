// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class AppLibraryMappersTests: XCTestCase {

    func testSeparatesPinnedLaunchersAndSortsGamesDeterministically() {
        let connection = ConnectionSummary(id: "mid:den", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let apps = sampleLibraryApps()

        let all = appLibraryPageState(AppLibraryInputs(connectionId: connection.id, connections: [connection], libraryApps: apps))
        XCTAssertEqual(all.pcName, "Den PC")
        XCTAssertNil(all.emptyTitle)
        XCTAssertEqual(all.launchers.map(\.id), ["desktop", "steam"])
        XCTAssertEqual(all.games.map(\.id), ["hades", "alan", "celeste"])
        XCTAssertTrue(all.games[0].isRunning)
        XCTAssertTrue(all.games[1].badges.contains { $0.id == "hdr" })
        XCTAssertLessThanOrEqual(all.games[1].badges.count, 2)

        let byName = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            selectedSort: .nameAZ
        ))
        XCTAssertEqual(byName.games.map(\.id), ["alan", "celeste", "hades"])

        let filtered = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            searchQuery: "cel"
        ))
        XCTAssertTrue(filtered.launchers.isEmpty)
        XCTAssertEqual(filtered.games.map(\.id), ["celeste"])
    }

    private func sampleLibraryApps() -> [ScreenApp] {
        [
            ScreenApp(id: "desktop", kind: .desktop, name: "Desktop"),
            ScreenApp(id: "steam", kind: .steamBigPicture, name: "Steam Big Picture"),
            ScreenApp(id: "celeste", kind: .game, name: "Celeste", source: "Steam", lastPlayed: 1_700_000_100, playtimeMinutes: 120),
            ScreenApp(id: "hades", kind: .game, name: "Hades II", running: true, source: "Steam", lastPlayed: 1_700_000_050),
            ScreenApp(
                id: "alan",
                kind: .game,
                name: "Alan Wake 2",
                source: "Epic",
                lastPlayed: 1_700_000_900,
                playtimeMinutes: 600,
                hdrSupported: true
            )
        ]
    }

    func testFilterChipsCustomSettingsAndInspectorMetadata() throws {
        let connection = ConnectionSummary(id: "mid:den", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let hades = richHadesFixture()
        let uninstalled = ScreenApp(id: "old", kind: .game, name: "Old Game", source: "GOG", installed: false)

        let state = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: [hades, uninstalled],
            selectedFilter: .customSettings,
            inspectedAppId: "hades",
            globalStreamSettings: StreamQuickSettings(resolution: .r1440p),
            pcStreamOverride: StreamSettingsOverride(refresh: .hz120),
            appStreamOverrides: ["hades": StreamSettingsOverride(hdr: .on)],
            displayMetrics: ScreenDisplayMetrics(width: 3456, height: 2234, refreshHz: 120, supportsHdr10: true),
            locale: Locale(identifier: "en_US"),
            now: now
        ))
        XCTAssertEqual(state.games.map(\.id), ["hades"])
        XCTAssertTrue(state.filterChips.contains { $0.filter == .installed })
        XCTAssertTrue(state.filterChips.contains { $0.filter == .running })
        XCTAssertTrue(state.filterChips.contains { $0.filter == .customSettings })
        XCTAssertTrue(state.filterChips.contains { $0.filter == .source("Steam") })
        XCTAssertTrue(state.filterChips.contains { $0.filter == .source("GOG") })

        let inspector = try XCTUnwrap(state.inspector)
        XCTAssertEqual(inspector.id, "hades")
        XCTAssertEqual(inspector.heroRequest?.variant, .hero)
        XCTAssertEqual(inspector.heroRequest?.etag, "hero-1")
        XCTAssertEqual(inspector.logoRequest?.variant, .logo)
        XCTAssertNotNil(inspector.closeConfirm)
        XCTAssertTrue(inspector.streamSettings.isCustomized)
        XCTAssertEqual(inspector.streamSettings.badgeText, "Custom")
        XCTAssertEqual(inspector.streamSettings.resolutionOptions.first?.label, "Default (1440p)")
        XCTAssertEqual(inspector.streamSettings.refreshOptions.first?.label, "Default (120 Hz)")
        XCTAssertEqual(inspector.streamSettings.autoSummary, "Auto (3456×2234 · 120 Hz · HDR10)")
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "playtime" && $0.value == "3 hours" })
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "year" && $0.value == "2024" })
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "genres" && $0.value == "Action, Roguelike" })
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "source" && $0.value == "Steam" })
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "lastPlayed" && $0.value == "1 hour ago" })
        XCTAssertTrue(inspector.metadataRows.contains { $0.id == "size" && $0.value == "12 GB" })
    }

    func testTheInstallSizeSpeaksTheInjectedLocale() {
        func size(_ bytes: Int64, _ locale: String) -> String? {
            let state = appLibraryPageState(AppLibraryInputs(
                connectionId: "mid:den",
                connections: [],
                libraryApps: [ScreenApp(id: "game", kind: .game, name: "Game", sizeOnDiskBytes: bytes)],
                inspectedAppId: "game",
                locale: Locale(identifier: locale)
            ))
            return state.inspector?.metadataRows.first { $0.id == "size" }?.value
        }
        XCTAssertEqual(size(1_500_000_000, "en_US"), "1.5 GB")
        XCTAssertEqual(size(1_500_000_000, "de_DE")?.prefix(3), "1,5")
        XCTAssertEqual(size(512_000, "en_US"), "512 kB", "the format style's spelling")
    }

    private func richHadesFixture() -> ScreenApp {
        let art = ScreenAppArtCatalog(
            cover: ScreenAppArtVariantInfo(available: true, etag: "cov-1"),
            hero: ScreenAppArtVariantInfo(available: true, etag: "hero-1"),
            logo: ScreenAppArtVariantInfo(available: true, etag: "logo-1")
        )
        return ScreenApp(
            id: "hades",
            kind: .game,
            name: "Hades II",
            running: true,
            source: "Steam",
            installed: true,
            lastPlayed: 1_700_006_400,
            playtimeMinutes: 185,
            sizeOnDiskBytes: 12_000_000_000,
            releaseYear: 2024,
            genres: ["Action", "Roguelike"],
            art: art,
            hdrSupported: true
        )
    }

    func testEmptySearchQueryReturnsEmptyStateTitleAndClearFilters() {
        let connection = ConnectionSummary(id: "mid:den", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let empty = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: [ScreenApp(id: "celeste", kind: .game, name: "Celeste")],
            searchQuery: "no-such-game"
        ))
        XCTAssertTrue(empty.games.isEmpty)
        XCTAssertTrue(empty.launchers.isEmpty)
        XCTAssertEqual(empty.emptyTitle, "No matching apps")
        XCTAssertTrue(empty.hasActiveFilters)
    }

    func testFallsBackToMoonlightAppsPreservingHdrSupported() {
        let connection = ConnectionSummary(
            id: "moonlight:apollo-1",
            name: "Loft PC",
            address: "192.168.1.21",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight,
            vendor: .apollo
        )
        let state = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            moonlightApps: [
                MoonlightApp(id: "1", title: "Desktop", hdrSupported: false),
                MoonlightApp(id: "2", title: "Balatro", hdrSupported: true)
            ]
        ))
        XCTAssertEqual(state.launchers.map(\.name), ["Desktop"])
        XCTAssertEqual(state.games.map(\.name), ["Balatro"])
        XCTAssertTrue(state.games[0].badges.contains { $0.id == "hdr" })
        XCTAssertEqual(state.games[0].coverRequest?.appId, "2")
    }

    func testHiddenAppsAreExcludedFromLibraryGridFiltersSearchAndInspector() {
        let connection = ConnectionSummary(id: "mid:den", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let apps = [
            ScreenApp(id: "desktop", kind: .desktop, name: "Desktop"),
            ScreenApp(id: "celeste", kind: .game, name: "Celeste", source: "Steam"),
            ScreenApp(id: "secret", kind: .game, name: "Secret Tool", source: "Origin", hidden: true)
        ]

        let all = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            inspectedAppId: "secret"
        ))
        XCTAssertEqual(all.games.map(\.id), ["celeste"])
        XCTAssertEqual(all.countSummary, "2 apps")
        XCTAssertFalse(all.filterChips.contains { $0.filter == .source("Origin") })
        XCTAssertNil(all.inspector)

        let searched = appLibraryPageState(AppLibraryInputs(
            connectionId: connection.id,
            connections: [connection],
            libraryApps: apps,
            searchQuery: "Secret"
        ))
        XCTAssertTrue(searched.games.isEmpty)
        XCTAssertEqual(searched.emptyTitle, "No matching apps")
    }
}

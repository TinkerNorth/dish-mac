// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import XCTest
@testable import Dish

/// Verifies Dish 1.0 / D-88 Mac native contracts:
/// - D-49 & D-61: every Mac context-menu state (`C0`–`C15`, `B0`–`B29`, `P0`–`P29`, `A0`–`A38`)
///   matches `Tests/Fixtures/mac-context-menu.json` byte-for-byte in groups, order, and Title Case.
/// - D-51: single-Tab-stop roving grid navigation and type-select.
/// - D-65: reactive rail auto-collapse formula.
/// - D-69: live session pill (`S0`–`S9`) multi-PC worst-first ordering & grouped reconnect.
/// - D-71 / D-79: `MenuBarExtra` `Stop streaming` visibility & pseudolocale fixture load.
final class MacContextMenuContractTests: XCTestCase {

    struct ContractDocument: Decodable {
        struct Entry: Decodable {
            let id: String
            let title: String
            let groups: [[String]]?
        }

        let decision: String
        let controller: [Entry]
        let binding: [Entry]
        let pc: [Entry]
        let play: [Entry]
    }

    func testEveryControllerStateMatchesMacContextMenuContract() throws {
        let contract = try loadContract()
        XCTAssertEqual(contract.decision, "D-49")
        XCTAssertEqual(contract.controller.count, 16, "C0 through C15")
        for entry in contract.controller {
            let spec = controllerSpec(for: entry.id)
            if let expected = entry.groups {
                let unwrapped = try XCTUnwrap(spec, "\(entry.id) must produce a command spec")
                let groups = controllerCardCommandGroups(unwrapped, words: .app)
                let actual = groups.map { $0.items.map(\.title) }
                XCTAssertEqual(actual, expected, "\(entry.id) (\(entry.title)) mismatch")
                XCTAssertLessThanOrEqual(groups.count, 3, "\(entry.id): at most 3 groups")
                XCTAssertLessThanOrEqual(groups.flatMap(\.items).count, 5, "\(entry.id): at most 5 items")
                XCTAssertEqual(actual.first, ["Open"], "\(entry.id): Open alone in first group")
                let accessibility = accessibilityCardCommands(from: groups)
                XCTAssertFalse(accessibility.contains { $0.kind == .open }, "\(entry.id): VoiceOver omits Open")
            } else {
                XCTAssertNil(spec, "\(entry.id) has no Mac context menu")
            }
        }
    }

    func testEveryBindingStateMatchesMacContextMenuContract() throws {
        let contract = try loadContract()
        XCTAssertEqual(contract.binding.count, 30, "B0 through B29")
        for entry in contract.binding {
            let spec = bindingSpec(for: entry.id)
            if let expected = entry.groups {
                let unwrapped = try XCTUnwrap(spec, "\(entry.id) must produce a command spec")
                let groups = bindingCardCommandGroups(unwrapped, words: .app)
                let actual = groups.map { $0.items.map(\.title) }
                XCTAssertEqual(actual, expected, "\(entry.id) (\(entry.title)) mismatch")
                XCTAssertLessThanOrEqual(groups.count, 3, "\(entry.id): at most 3 groups")
                XCTAssertLessThanOrEqual(groups.flatMap(\.items).count, 5, "\(entry.id): at most 5 items")
                XCTAssertEqual(actual.first, ["Open"], "\(entry.id): Open alone in first group")
                XCTAssertEqual(actual.last, ["Unbind"], "\(entry.id): Unbind alone in last group")
                let accessibility = accessibilityCardCommands(from: groups)
                XCTAssertFalse(accessibility.contains { $0.kind == .open }, "\(entry.id): VoiceOver omits Open")
            } else {
                XCTAssertNil(spec, "\(entry.id) has no Mac context menu")
            }
        }
    }

    func testEveryPcStateMatchesMacContextMenuContract() throws {
        let contract = try loadContract()
        XCTAssertEqual(contract.pc.count, 30, "P0 through P29")
        for entry in contract.pc {
            let spec = pcSpec(for: entry.id)
            if let expected = entry.groups {
                let unwrapped = try XCTUnwrap(spec, "\(entry.id) must produce a command spec")
                let groups = pcCardCommandGroups(unwrapped, words: .app)
                let actual = groups.map { $0.items.map(\.title) }
                XCTAssertEqual(actual, expected, "\(entry.id) (\(entry.title)) mismatch")
                XCTAssertLessThanOrEqual(groups.count, 3, "\(entry.id): at most 3 groups")
                XCTAssertLessThanOrEqual(groups.flatMap(\.items).count, 5, "\(entry.id): at most 5 items")
                XCTAssertEqual(actual.first, ["Open"], "\(entry.id): Open alone in first group")
                let accessibility = accessibilityCardCommands(from: groups)
                XCTAssertFalse(accessibility.contains { $0.kind == .open }, "\(entry.id): VoiceOver omits Open")
            } else {
                XCTAssertNil(spec, "\(entry.id) has no Mac context menu")
            }
        }
    }

    func testEveryPlayStateMatchesMacContextMenuContract() throws {
        let contract = try loadContract()
        XCTAssertEqual(contract.play.count, 39, "A0 through A38")
        for entry in contract.play {
            let spec = playSpec(for: entry.id)
            if let expected = entry.groups {
                let unwrapped = try XCTUnwrap(spec, "\(entry.id) must produce a Play command spec")
                let groups = playCardCommandGroups(unwrapped, words: .app)
                let actual = groups.map { $0.items.map(\.title) }
                XCTAssertEqual(actual, expected, "\(entry.id) (\(entry.title)) mismatch")
                XCTAssertLessThanOrEqual(groups.count, 2, "\(entry.id): Play card has at most 2 groups (Stop in group 1)")
                XCTAssertEqual(actual.first, ["Open"], "\(entry.id): Open alone in first group")
            } else {
                XCTAssertNil(spec, "\(entry.id) has no Mac context menu")
            }
        }
        let libGroups = libraryAppCommandGroups(
            LibraryAppCommandSpec(canResetSettings: true, canCloseApp: true),
            words: .app
        )
        XCTAssertEqual(libGroups.first?.items.first?.kind, .open, "Library card group 0 must expose .open so Command-O works")
    }

    func testPseudolocaleFixtureLoadsAsValidXcstrings() throws {
        let data = try Data(contentsOf: fixtureURL("Dish_macOS_en_XA.xcstrings"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 100)
    }

    func testRovingGridNavigationAndTypeSelect() {
        XCTAssertEqual(rovingNextIndex(current: 0, direction: .right, count: 4, columns: 2), 1)
        XCTAssertEqual(rovingNextIndex(current: 0, direction: .down, count: 4, columns: 2), 2)
        XCTAssertEqual(rovingNextIndex(current: 3, direction: .left, count: 4, columns: 2), 2)
        XCTAssertEqual(rovingNextIndex(current: 2, direction: .up, count: 4, columns: 2), 0)
        XCTAssertEqual(rovingNextIndex(current: 3, direction: .right, count: 4, columns: 2), 3, "never wraps")
        XCTAssertEqual(rovingNextIndex(current: 0, direction: .left, count: 4, columns: 2), 0, "never wraps")
        XCTAssertEqual(rovingTypeSelectIndex(prefix: "sw", names: ["DualSense", "Switch Pro", "Xbox Series"]), 1)
        XCTAssertNil(rovingTypeSelectIndex(prefix: "z", names: ["DualSense"]))
    }

    func testReactiveRailAutoCollapseFormula() {
        XCTAssertFalse(railAutoCollapseNeeded(windowWidth: 1040, cardWidth: 340))
        XCTAssertFalse(railAutoCollapseNeeded(windowWidth: 993, cardWidth: 340))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 992, cardWidth: 340))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 900, cardWidth: 340))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 640, cardWidth: 340))
    }

    func testMenuBarShowsStopStreamingOnlyWhileLive() {
        let idle = menuBarState(connections: [], slots: [], words: .app)
        XCTAssertFalse(idle.showsStopStreaming)
        XCTAssertTrue(idle.showsScanAgain)
        XCTAssertEqual(menuBarIconState(connections: [], slots: [], words: .app).symbolName, "gamecontroller")

        let pc = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let pad = ControllerSlot(id: "p1", name: "DualSense", boundConnectionId: "pc1", boundStatus: pc)
        let live = menuBarState(connections: [pc], slots: [pad], mic: .live, words: .app)
        XCTAssertTrue(live.showsStopStreaming)
        XCTAssertFalse(live.showsScanAgain)
        XCTAssertEqual(live.micToggleTitle, L10n.app.muteMicrophoneMenu)
        XCTAssertEqual(live.sessions.map(\.id), ["pc1"])
        XCTAssertNil(live.sessions.first?.reconnectTitle)
        XCTAssertEqual(menuBarIconState(connections: [pc], slots: [pad], words: .app).symbolName, "gamecontroller.fill")

        let unstable = ConnectionSummary(id: "pc1", name: "Den", live: .unstable, boundSlotId: "p1", boundSlotIds: ["p1"])
        let troubled = menuBarState(connections: [unstable], slots: [pad], mic: .muted, words: .app)
        XCTAssertEqual(troubled.sessions.first?.reconnectTitle, L10n.app.reconnectMenu)
        XCTAssertEqual(troubled.micToggleTitle, L10n.app.unmuteMicrophoneMenu)
        XCTAssertEqual(menuBarIconState(connections: [unstable], slots: [pad], words: .app).symbolName, "exclamationmark.triangle.fill")
        let sessionLabels = troubled.sessions.flatMap { [$0.reconnectTitle, $0.disconnectTitle, $0.showPcTitle].compactMap(\.self) }
        for forbidden in ["Bind", "Forget", "Unbind", "Edit Binding", "Open Binding"] {
            XCTAssertFalse(sessionLabels.contains(forbidden), "D-50: MenuBarExtra must never expose card-editing command \(forbidden)")
        }
    }

    func testLiveSessionPillOrdersWorstFirstAndGroupsReconnect() throws {
        let healthy = ConnectionSummary(id: "ok", name: "Studio", live: .connected, boundSlotId: "p1")
        let unstable = ConnectionSummary(id: "warn", name: "Den", live: .unstable, boundSlotId: "p2")
        let lost = ConnectionSummary(id: "lost", name: "Loft", live: .connecting, boundSlotId: "p3")
        let pill = try XCTUnwrap(streamingPill(wake: WakeState(streamingSlotCount: 3), connections: [healthy, unstable, lost], words: .app))
        XCTAssertTrue(pill.hasTrouble)
        XCTAssertEqual(pill.rows.map(\.id), ["lost", "warn", "ok"], "worst session first: lost -> unstable -> healthy")
        XCTAssertEqual(pill.reconnectGroupLabel, L10n.app.reconnectNPcs(2))
    }
}

private extension MacContextMenuContractTests {

    func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
    }

    func loadContract() throws -> ContractDocument {
        let data = try Data(contentsOf: fixtureURL("mac-context-menu.json"))
        return try JSONDecoder().decode(ContractDocument.self, from: data)
    }

    func controllerSpec(for id: String) -> ControllerCardCommandSpec? {
        switch id {
        case "C0", "C3", "C5", "C6", "C13":
            return nil
        case "C1", "C2", "C4", "C14":
            return ControllerCardCommandSpec(connected: true, bound: false, canSwitchToDirect: false)
        case "C7", "C8", "C9", "C12":
            return ControllerCardCommandSpec(connected: true, bound: true, canSwitchToDirect: false)
        case "C10":
            return ControllerCardCommandSpec(connected: true, bound: false, canSwitchToDirect: true)
        case "C11":
            return ControllerCardCommandSpec(connected: true, bound: true, canSwitchToDirect: true)
        case "C15":
            return ControllerCardCommandSpec(connected: false, bound: false, canSwitchToDirect: false)
        default:
            XCTFail("Unhandled controller state \(id)")
            return nil
        }
    }

    func bindingSpec(for id: String) -> BindingCardCommandSpec? {
        switch id {
        case "B0", "B5", "B6", "B7", "B13", "B21":
            return nil
        case "B1", "B2", "B3", "B4", "B8", "B9", "B10", "B11", "B12",
             "B23", "B24", "B25", "B26", "B29":
            return BindingCardCommandSpec()
        case "B14":
            return BindingCardCommandSpec(fix: .pair)
        case "B15":
            return BindingCardCommandSpec(fix: .reconnect)
        case "B16", "B17":
            return BindingCardCommandSpec(primary: .bindElsewhere)
        case "B18":
            return BindingCardCommandSpec(primary: .tryAgain)
        case "B19":
            return BindingCardCommandSpec(fix: .allow)
        case "B20":
            return BindingCardCommandSpec(fix: .switchToDirect)
        case "B22":
            return BindingCardCommandSpec(fix: .seeAll)
        case "B27", "B28":
            return BindingCardCommandSpec(fix: .seeWhy)
        default:
            XCTFail("Unhandled binding state \(id)")
            return nil
        }
    }

    func pcSpec(for id: String) -> PcCardCommandSpec? {
        switch id {
        case "P0", "P9", "P19", "P27":
            return nil
        case "P1":
            return PcCardCommandSpec(primary: .pair, canDisconnect: false, canForget: false)
        case "P2", "P26":
            return PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: false)
        case "P3", "P16", "P28":
            return PcCardCommandSpec(primary: .connect, canDisconnect: false, canForget: true)
        case "P4":
            return PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: true)
        case "P5", "P6", "P7", "P8", "P17", "P18", "P20", "P21", "P22", "P25":
            return PcCardCommandSpec(primary: nil, canDisconnect: true, canForget: true)
        case "P10":
            return PcCardCommandSpec(primary: .reconnect, canDisconnect: true, canForget: true)
        case "P11", "P29":
            return PcCardCommandSpec(primary: .reconnectNow, canDisconnect: true, canForget: true)
        case "P12":
            return PcCardCommandSpec(primary: nil, canDisconnect: false, canForget: true)
        case "P13", "P14":
            return PcCardCommandSpec(primary: .pairAgain, canDisconnect: false, canForget: true)
        case "P15":
            return PcCardCommandSpec(primary: .howToUpdate, canDisconnect: false, canForget: true)
        case "P23":
            return PcCardCommandSpec(primary: .updateDish, canDisconnect: false, canForget: true)
        case "P24":
            return PcCardCommandSpec(primary: .tryAgain, canDisconnect: false, canForget: false)
        default:
            XCTFail("Unhandled PC state \(id)")
            return nil
        }
    }

    func playSpec(for id: String) -> PlayCardCommandSpec? {
        switch id {
        case "A0", "A30", "A31":
            return nil
        case "A1", "A2", "A3", "A8", "A9", "A10", "A11", "A12", "A13", "A14", "A15", "A16",
             "A21", "A22", "A23", "A24", "A25", "A26", "A33", "A36", "A37":
            return PlayCardCommandSpec()
        case "A4", "A5", "A6", "A7", "A18", "A19", "A20", "A38":
            return PlayCardCommandSpec(canShowHere: true, canSoundHere: true, canStop: true)
        case "A17":
            return PlayCardCommandSpec(canSoundHere: true)
        case "A27":
            return PlayCardCommandSpec(pcFix: .reconnectNow)
        case "A28":
            return PlayCardCommandSpec(pcFix: .pairAgain)
        case "A29":
            return PlayCardCommandSpec(canShowHere: true, canStop: true)
        case "A32":
            return PlayCardCommandSpec(canShowHere: true, canSoundHere: true, canSoundWithScreen: true, canStop: true)
        case "A34":
            return PlayCardCommandSpec(canStop: true)
        case "A35":
            return PlayCardCommandSpec(pcFix: .wakePc)
        default:
            XCTFail("Unhandled Play state \(id)")
            return nil
        }
    }
}

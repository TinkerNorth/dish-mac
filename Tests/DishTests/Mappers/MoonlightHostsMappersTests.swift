// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import XCTest
@testable import Dish
@testable import DishCore

/// The Moonlight hosts page as data: its empty states, a known host's row
/// with its chips, status, app picker, actions and menu, a discovered host's
/// row, the PIN card in the row that asked for it, and the inline add form.
final class MoonlightHostsMappersTests: XCTestCase {

    private let pc = MoonlightHost(name: "PC", address: "10.0.0.5", uniqueId: "abc")

    private func summary(_ live: LinkState, bound: [String] = []) -> ConnectionSummary {
        ConnectionSummary(
            id: pc.id,
            name: "PC",
            address: "10.0.0.5",
            live: live,
            boundSlotId: bound.first,
            kind: .moonlight,
            boundSlotIds: bound
        )
    }

    private func inputs(
        _ connections: [ConnectionSummary] = [],
        moonlight: MoonlightFacts = MoonlightFacts(),
        pin: MoonlightPinPrompt? = nil,
        primed: Bool = true,
        denied: Bool = false
    ) -> MoonlightHostsInputs {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = primed
        facts.localNetworkDenied = denied
        facts.moonlight = moonlight
        return MoonlightHostsInputs(connections: connections, slots: [], facts: facts, pin: pin)
    }

    private func onlyRow(_ inputs: MoonlightHostsInputs) throws -> MoonlightHostRowState {
        guard case let .rows(rows) = moonlightList(inputs), rows.count == 1 else { throw NotOneRow() }
        return rows[0]
    }

    private struct NotOneRow: Error {}

    // MARK: - Empty

    func testAnEmptyListLooksWhileTheSweepRuns() {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        facts.moonlight.scanning = true
        let inputs = MoonlightHostsInputs(connections: [], slots: [], facts: facts, pin: nil)
        XCTAssertEqual(moonlightList(inputs), .looking(LookingForPcsState(
            title: "Looking for PCs on your network…",
            message: "Scanning your network over mDNS and UDP broadcast. Hosts appear here as they answer.",
            getApp: "Get Sunshine",
            getAppURL: URL(string: "https://github.com/LizardByte/Sunshine"),
            customAction: "Custom connection",
            scanAction: "Scan again",
            scanEnabled: false
        )))
    }

    func testAnEmptyListAfterTheSweepOffersSunshineAndCustomConnection() {
        guard case let .nothing(nothing) = moonlightList(inputs()) else { return XCTFail("nothing found") }
        XCTAssertEqual(nothing.card.title, "No Moonlight hosts found")
        XCTAssertEqual(nothing.getApp, "Get Sunshine")
        XCTAssertEqual(nothing.getAppURL, URL(string: "https://github.com/LizardByte/Sunshine"))
        XCTAssertEqual(nothing.secondary, "Scan again")
        XCTAssertEqual(nothing.customAction, "Custom connection")
    }

    func testBeforeTheFirstScanEverTheListExplainsThePromptInstead() {
        let state = moonlightList(inputs(primed: false))
        XCTAssertEqual(state, .priming(PrimingCardState(
            title: "macOS will ask to let Dish find satellites on your network",
            message: "Dish finds and connects to satellites on your Wi-Fi. Allow local network access to scan.",
            action: "Continue",
            customAction: "Custom connection"
        )))
        XCTAssertEqual(moonlightHostsPageState(inputs(primed: false)).scan, scanControl(scanning: false, primed: false))
    }

    func testARefusedLocalNetworkShowsHintAndSystemSettings() {
        guard case let .nothing(nothing) = moonlightList(inputs(denied: true)) else {
            return XCTFail("expected nothing found with settings recovery")
        }
        XCTAssertEqual(nothing.card.hint, L10n.app.localNetworkDenied)
        XCTAssertEqual(nothing.settings?.title, "Open System Settings")
    }

    // MARK: - A known host

    func testAKnownHostsRowSaysItsKindTrustTierAndControllers() throws {
        let row = try onlyRow(inputs([summary(.saved, bound: ["a", "b"])]))
        XCTAssertEqual(row.title, "PC")
        XCTAssertEqual(row.kindLine, "Moonlight host (Sunshine, Apollo or Wolf)")
        XCTAssertEqual(row.address, "10.0.0.5")
        XCTAssertEqual(row.dot, DishTheme.muted)
        XCTAssertEqual(row.chips.map(\.text), [linkTierText(.moonlight), "Remembered", "2 controllers"])
        XCTAssertEqual(row.menu, RowMenuState(label: "More actions for PC", forget: "Forget"))
        XCTAssertNil(row.app, "no probe has listed apps yet")
        XCTAssertNil(row.pin)
    }

    func testAKnownHostsActionsFollowItsSessionAndWaitOutAPairing() throws {
        var facts = MoonlightFacts()
        facts.phases = [pc.id: .failed(.appAlreadyRunning)]
        let row = try onlyRow(inputs([summary(.ready)], moonlight: facts))
        XCTAssertEqual(row.actions.map(\.kind), [.quitApp, .retry])
        XCTAssertEqual(row.actions.map(\.title), ["Close the app on PC", "Retry"])
        XCTAssertEqual(row.statusLine, "Another device is using PC")
        facts.pairingInFlight = [pc.id]
        XCTAssertEqual(try onlyRow(inputs([summary(.ready)], moonlight: facts)).actions.map(\.enabled), [false, false])
    }

    func testANeverPairedHostOffersPair() throws {
        let row = try onlyRow(inputs([summary(.stale)]))
        XCTAssertEqual(row.actions, [MoonlightActionState(kind: .pair, title: "Pair", enabled: true)])
        XCTAssertEqual(row.statusLine, "Not paired yet")
    }

    // MARK: - The app picker

    func testTheAppPickerListsAutoThenEachAppAndNotesWhatAutoStarts() throws {
        var facts = MoonlightFacts()
        facts.apps = [pc.id: [
            MoonlightApp(id: "1", title: "Desktop", hdrSupported: false),
            MoonlightApp(id: "2", title: "", hdrSupported: false)
        ]]
        let picker = try XCTUnwrap(try onlyRow(inputs([summary(.ready)], moonlight: facts)).app)
        XCTAssertEqual(picker.label, "App")
        XCTAssertEqual(
            picker.options,
            [AppOption(id: "", title: "Auto"), AppOption(id: "1", title: "Desktop"), AppOption(id: "2", title: "2")]
        )
        XCTAssertEqual(picker.selection, "")
        XCTAssertEqual(picker.note, "Without a pick, Dish starts whatever PC lists first.")
        facts.pickedApps = [pc.id: "1"]
        let picked = try XCTUnwrap(try onlyRow(inputs([summary(.ready)], moonlight: facts)).app)
        XCTAssertEqual(picked.selection, "1")
        XCTAssertNil(picked.note)
    }

    func testAHostWhoseProbeListedNoAppsHasNoPicker() {
        var facts = MoonlightFacts()
        facts.apps = [pc.id: []]
        XCTAssertNil(appPicker(pc.id, host: "PC", facts: facts))
    }

    // MARK: - A discovered host

    func testAHostOnlyAScanKnowsIsNotPairedAndHasNothingToForget() throws {
        var facts = MoonlightFacts()
        facts.discovered = [pc]
        let row = try onlyRow(inputs(moonlight: facts))
        XCTAssertEqual(row.chips.map(\.text), [linkTierText(.moonlight), "Not paired"])
        XCTAssertEqual(row.actions, [MoonlightActionState(kind: .pair, title: "Pair", enabled: true)])
        XCTAssertNil(row.menu)
        facts.pairingInFlight = [pc.id]
        XCTAssertEqual(
            try onlyRow(inputs(moonlight: facts)).actions,
            [MoonlightActionState(kind: .pair, title: "Pairing…", enabled: false)]
        )
    }

    // MARK: - The PIN card

    func testThePinShowsInTheRowOfTheHostThatMintedIt() throws {
        let prompt = MoonlightPinPrompt(host: pc, pin: "0451")
        let row = try onlyRow(inputs([summary(.stale)], pin: prompt))
        XCTAssertEqual(row.pin, MoonlightPinCardState(
            title: "Pair with PC",
            cells: ["0", "4", "5", "1"],
            prompt: "Type 0451 into the Moonlight or Sunshine page on PC.",
            waiting: "Waiting for the host to accept the PIN…",
            cancel: "Cancel",
            newCode: "New code"
        ))
        XCTAssertNil(pinCard(on: "moonlight:other", prompt), "another host's row shows no card")
    }

    // MARK: - The page

    func testThePageOffersCustomConnectionAndQuietSearchingBarWhenHostsExist() {
        var scanning = MoonlightFacts()
        scanning.scanning = true
        let active = moonlightHostsPageState(inputs([summary(.ready)], moonlight: scanning))
        XCTAssertEqual(active.foundTitle, "Found on network")
        XCTAssertEqual(active.customConnectionTitle, "Custom connection")
        XCTAssertEqual(active.scan, ScanControlState(title: "Scanning…", enabled: false, showsBar: true, statusLabel: "Searching…"))
        XCTAssertEqual(
            moonlightHostsPageState(inputs()).scan,
            scanControl(scanning: false)
        )
    }

    func testThePageScansItsOwnHosts() {
        var facts = MoonlightFacts()
        facts.scanning = true
        XCTAssertEqual(
            moonlightHostsPageState(inputs(moonlight: facts)).scan,
            scanControl(scanning: true, hasAnyPcs: false)
        )
        XCTAssertEqual(moonlightHostsPageState(inputs()).scan, scanControl(scanning: false))
    }
}

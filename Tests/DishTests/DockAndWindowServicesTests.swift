// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Verifies the trouble-only Dock badge policy, window frame clamping (D-65/D-80),
/// and AppIntents status & destination helpers.
final class DockAndWindowServicesTests: XCTestCase {

    func testDockBadgeNeverShowsWhenVisibleOrHealthyStreaming() {
        let healthy = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let unstable = ConnectionSummary(id: "pc2", name: "Loft", live: .unstable, boundSlotId: "p2", boundSlotIds: ["p2"])
        let slot = ControllerSlot(id: "p1", name: "DualSense", boundConnectionId: "pc1", boundStatus: healthy)
        var optionalUpdate = UpdateStatus(phase: .available, currentVersion: "1.0.0")
        optionalUpdate.required = false

        XCTAssertNil(dockBadgeLabel(windowVisible: false, connections: [healthy], slots: [slot], update: optionalUpdate))
        XCTAssertNil(dockBadgeLabel(windowVisible: true, connections: [unstable], slots: [slot], update: optionalUpdate))
    }

    func testDockBadgeShowsExclamationOnlyOnHiddenTroubleOrRequiredUpdate() {
        let unstable = ConnectionSummary(id: "pc1", name: "Den", live: .unstable, boundSlotId: "p1", boundSlotIds: ["p1"])
        let lost = ConnectionSummary(id: "pc2", name: "Loft", live: .connecting, boundSlotId: "p2", boundSlotIds: ["p2"])
        let slot = ControllerSlot(id: "p2", name: "DualSense", boundConnectionId: "pc2", boundStatus: lost)
        var requiredUpdate = UpdateStatus(phase: .available, currentVersion: "1.0.0")
        requiredUpdate.required = true

        XCTAssertEqual(dockBadgeLabel(windowVisible: false, connections: [unstable], slots: [], update: UpdateStatus()), "!")
        XCTAssertEqual(dockBadgeLabel(windowVisible: false, connections: [lost], slots: [slot], update: UpdateStatus()), "!")
        XCTAssertEqual(dockBadgeLabel(windowVisible: false, connections: [], slots: [], update: requiredUpdate), "!")
        XCTAssertNil(dockBadgeLabel(windowVisible: true, connections: [], slots: [], update: requiredUpdate))
    }

    @MainActor
    func testDockBadgeControllerDeduplicatesAndClearsImmediatelyWhenHealthy() {
        var applied: [String?] = []
        let controller = DockBadgeController { applied.append($0) }
        let unstable = ConnectionSummary(id: "pc1", name: "Den", live: .unstable, boundSlotId: "p1", boundSlotIds: ["p1"])
        let healthy = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])

        controller.update(LiveHealthSnapshot(windowVisible: false, connections: [unstable], slots: [], update: UpdateStatus()))
        controller.update(LiveHealthSnapshot(windowVisible: false, connections: [unstable], slots: [], update: UpdateStatus()))
        controller.update(LiveHealthSnapshot(windowVisible: false, connections: [healthy], slots: [], update: UpdateStatus()))

        XCTAssertEqual(applied, ["!", nil])
    }

    func testWindowFrameRestorerClampsOffscreenUndersizedAndOversizedFrames() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let minSize = CGSize(width: 640, height: 560)

        let valid = CGRect(x: 100, y: 100, width: 1040, height: 660)
        XCTAssertEqual(clampedWindowFrame(valid, minSize: minSize, visibleFrame: visible), valid)

        let tooSmallAndOffscreen = CGRect(x: -500, y: 2000, width: 300, height: 200)
        XCTAssertEqual(
            clampedWindowFrame(tooSmallAndOffscreen, minSize: minSize, visibleFrame: visible),
            CGRect(x: 0, y: 875 + 25 - 560, width: 640, height: 560)
        )

        let tooLarge = CGRect(x: 100, y: 100, width: 2000, height: 1500)
        XCTAssertEqual(
            clampedWindowFrame(tooLarge, minSize: minSize, visibleFrame: visible),
            visible
        )
    }

    func testIntentStatusSummaryAndPlaceMapping() {
        let live = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let pad = ControllerSlot(id: "p1", name: "DualSense", boundConnectionId: "pc1", boundStatus: live)
        XCTAssertEqual(intentStatusSummary(connections: [live], slots: [pad]), "Den · 1 of 1 online · 1 pad")
        XCTAssertEqual(DishPlaceEntity.diagnostics.externalRequest, .showPage(.diagnostics))
        XCTAssertEqual(DishPlaceEntity.settings.externalRequest, .showDestination(.settings))
    }

    @MainActor
    func testLiveHealthSnapshotRemainsStableAcrossHostTelemetryTicks() {
        let conn = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let pad = ControllerSlot(id: "p1", name: "DualSense", boundConnectionId: "pc1", boundStatus: conn)

        let first = LiveHealthSnapshot(windowVisible: false, connections: [conn], slots: [pad], update: UpdateStatus())
        let second = LiveHealthSnapshot(windowVisible: false, connections: [conn], slots: [pad], update: UpdateStatus())
        XCTAssertEqual(first, second, "1 Hz RTT / retry ticks must produce identical narrow health snapshots (D-82)")
        XCTAssertEqual(menuBarIconState(health: first), menuBarIconState(health: second))
        XCTAssertEqual(menuBarIconState(health: first).symbolName, "gamecontroller.fill")
        let liveText = pcCardLiveSessionValue(
            connectionId: "pc1",
            context: PcCardLiveSessionContext(
                live: .connected,
                showsLatency: true,
                lastCloseReason: nil,
                baseText: L10n.app.streaming,
                baseTone: DishTheme.onSurface
            ),
            telemetry: ["pc1": HostLiveTelemetry(latencyMs: 1.4, retryInSeconds: nil)]
        )
        XCTAssertTrue(liveText.contains("1 ms"))
    }

    func testPairedPcEntityStringQueryFiltersByNameAndAddress() {
        let den = PairedPcEntity(id: "pc1", name: "Living Room PC", address: "192.168.1.40", isMoonlight: false)
        let loft = PairedPcEntity(id: "pc2", name: "Apollo", address: "10.0.0.22", isMoonlight: true)
        let all = [den, loft]

        XCTAssertEqual(filterPairedPcEntities(all, query: ""), all)
        XCTAssertEqual(filterPairedPcEntities(all, query: "apollo").map(\.id), ["pc2"])
        XCTAssertEqual(filterPairedPcEntities(all, query: "192.168").map(\.id), ["pc1"])
        XCTAssertEqual(filterPairedPcEntities(all, query: "nowhere"), [])
    }

    @MainActor
    func testEditMenuStateReflectsProbeCapabilities() {
        @MainActor
        final class Box {
            var current = EditMenuCapabilities()
        }
        let box = Box()
        let state = EditMenuState { box.current }
        XCTAssertEqual(state.capabilities, EditMenuCapabilities())

        box.current = EditMenuCapabilities(canCut: true, canCopy: true, canPaste: true, canDelete: true, canSelectAll: true)
        state.refresh()
        XCTAssertTrue(state.capabilities.canCut)
        XCTAssertTrue(state.capabilities.canPaste)

        box.current = EditMenuCapabilities(canCut: false, canCopy: false, canPaste: false, canDelete: false, canSelectAll: false)
        state.refresh()
        XCTAssertFalse(state.capabilities.canCut)
        XCTAssertFalse(state.capabilities.canSelectAll)
    }
}

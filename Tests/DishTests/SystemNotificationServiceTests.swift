// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import UserNotifications
import XCTest
@testable import Dish

/// Verifies interactive macOS notification category/action routing and
/// background-only trouble & update alert deduplication.
final class SystemNotificationServiceTests: XCTestCase {

    func testExplicitActionsRouteDirectly() {
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.backgroundCategory,
                actionId: SystemNotificationID.showAction,
                connectionId: nil
            ),
            .showHome
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.connectionTroubleCategory,
                actionId: SystemNotificationID.reconnectAction,
                connectionId: "mid:den"
            ),
            .reconnectPc(connectionId: "mid:den")
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.connectionTroubleCategory,
                actionId: SystemNotificationID.reconnectAction,
                connectionId: nil
            ),
            .showHome
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.streamingActiveCategory,
                actionId: SystemNotificationID.stopStreamingAction,
                connectionId: nil
            ),
            .stopStreaming
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.updateAvailableCategory,
                actionId: SystemNotificationID.showSettingsAction,
                connectionId: nil
            ),
            .showSettings
        )
    }

    func testDefaultBannerClickAndDismissRouteByCategory() {
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.connectionTroubleCategory,
                actionId: UNNotificationDefaultActionIdentifier,
                connectionId: "mid:den"
            ),
            .showPc(connectionId: "mid:den")
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.updateAvailableCategory,
                actionId: UNNotificationDefaultActionIdentifier,
                connectionId: nil
            ),
            .showSettings
        )
        XCTAssertEqual(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.backgroundCategory,
                actionId: UNNotificationDefaultActionIdentifier,
                connectionId: nil
            ),
            .showHome
        )
        XCTAssertNil(
            routeSystemNotificationAction(
                categoryId: SystemNotificationID.connectionTroubleCategory,
                actionId: UNNotificationDismissActionIdentifier,
                connectionId: "mid:den"
            )
        )
    }

    func testBackgroundTroubleAlertFiresOnlyWhileHiddenAndDeduplicates() {
        var tracker = BackgroundAlertTracker()
        let unstable = ConnectionSummary(id: "pc1", name: "Den", live: .unstable, boundSlotId: "p1", boundSlotIds: ["p1"])
        let healthy = ConnectionSummary(id: "pc1", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let slot = ControllerSlot(id: "p1", name: "DualSense", boundConnectionId: "pc1", boundStatus: unstable)

        let visibleEmission = tracker.evaluate(LiveHealthSnapshot(
            windowVisible: true,
            connections: [unstable],
            slots: [slot],
            update: UpdateStatus()
        ))
        XCTAssertTrue(visibleEmission.troubledPcs.isEmpty, "never alert while window is visible")

        let firstHidden = tracker.evaluate(LiveHealthSnapshot(
            windowVisible: false,
            connections: [unstable],
            slots: [slot],
            update: UpdateStatus()
        ))
        XCTAssertEqual(firstHidden.troubledPcs.map(\.id), ["pc1"])

        let repeatedHidden = tracker.evaluate(LiveHealthSnapshot(
            windowVisible: false,
            connections: [unstable],
            slots: [slot],
            update: UpdateStatus()
        ))
        XCTAssertTrue(repeatedHidden.troubledPcs.isEmpty, "deduplicates ongoing trouble")

        let recovered = tracker.evaluate(LiveHealthSnapshot(
            windowVisible: false,
            connections: [healthy],
            slots: [slot],
            update: UpdateStatus()
        ))
        XCTAssertEqual(recovered.recoveredIds, ["pc1"])

        let secondTrouble = tracker.evaluate(LiveHealthSnapshot(
            windowVisible: false,
            connections: [unstable],
            slots: [slot],
            update: UpdateStatus()
        ))
        XCTAssertEqual(secondTrouble.troubledPcs.map(\.id), ["pc1"], "alerts again after recovery")
    }

    func testUpdateAlertEmitsOncePerVersionWhileHidden() {
        var tracker = BackgroundAlertTracker()
        var available = UpdateStatus(phase: .available, currentVersion: "1.0.0")
        available.availableVersion = "1.1.0"

        let visible = tracker.evaluate(LiveHealthSnapshot(windowVisible: true, connections: [], slots: [], update: available))
        XCTAssertNil(visible.availableUpdateVersion)

        let hiddenFirst = tracker.evaluate(LiveHealthSnapshot(windowVisible: false, connections: [], slots: [], update: available))
        XCTAssertEqual(hiddenFirst.availableUpdateVersion, "1.1.0")

        let hiddenRepeat = tracker.evaluate(LiveHealthSnapshot(windowVisible: false, connections: [], slots: [], update: available))
        XCTAssertNil(hiddenRepeat.availableUpdateVersion)
    }
}

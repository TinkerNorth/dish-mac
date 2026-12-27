// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishEngine
import XCTest
@testable import Dish

/// The AppKit seams of the app entry: the version the bundle reports and
/// the close-to-background rule.
@MainActor
final class DishAppTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    func testABareBinaryReadsTheZeroVersion() {
        XCTAssertEqual(bundleVersion(Bundle(for: DishAppTests.self)), "0.0.0", "a test bundle carries no strict triple")
    }

    func testClosingTheLastWindowQuitsOnlyWhenBackgroundIsOff() {
        let delegate = DishAppDelegate()
        let background = BackgroundPreferenceStore(defaults: defaults)
        let announcer = RecordingAnnouncer()
        delegate.bind(background: background, announcer: announcer)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared), "the default keeps Dish running")
        XCTAssertEqual(announcer.announcements, 1, "the first hide is announced")
        XCTAssertTrue(background.state.noticeShown, "and remembered")
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        XCTAssertEqual(announcer.announcements, 1, "the second hide is silent")
        background.setRunInBackground(false)
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        XCTAssertEqual(announcer.announcements, 1, "quitting announces nothing")
    }

    func testTheNoticeIsRememberedAcrossLaunches() {
        let first = DishAppDelegate()
        let announcer = RecordingAnnouncer()
        first.bind(background: BackgroundPreferenceStore(defaults: defaults), announcer: announcer)
        XCTAssertFalse(first.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        let second = DishAppDelegate()
        second.bind(background: BackgroundPreferenceStore(defaults: defaults), announcer: announcer)
        XCTAssertFalse(second.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        XCTAssertEqual(announcer.announcements, 1, "a relaunch reads the stored flag")
    }

    func testAnUnboundDelegateQuits() {
        XCTAssertTrue(DishAppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    func testDockReopenOpensMainWindowOnlyWhenNoWindowsAreVisible() {
        let delegate = DishAppDelegate()
        var reopens = 0
        delegate.bind(
            background: BackgroundPreferenceStore(defaults: defaults),
            announcer: RecordingAnnouncer(),
            lifecycle: DishAppDelegate.LifecycleHooks(reopenMainWindow: { reopens += 1 })
        )
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true))
        XCTAssertEqual(reopens, 0)
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertEqual(reopens, 1)
    }

    func testDockMenuBuildsStatusReconnectStopMicShowAndScan() throws {
        let delegate = DishAppDelegate()
        var reconnected: [String] = []
        var stopped = 0
        var toggledMic = 0
        var showed = 0
        var scanned = 0
        let state = DockMenuState(
            statusSummary: "Den",
            troubledReconnects: [DockMenuReconnectItem(id: "pc1", title: "Reconnect Den")],
            stopStreamingTitle: "Stop streaming",
            micToggleTitle: "Mute Microphone",
            showDishTitle: "Show Dish",
            scanAgainTitle: "Scan Again",
            scanEnabled: true
        )
        delegate.bind(
            background: BackgroundPreferenceStore(defaults: defaults),
            announcer: RecordingAnnouncer(),
            dockState: { state },
            dockActions: DockMenuController.Actions(
                reconnectPc: { reconnected.append($0) },
                stopStreaming: { stopped += 1 },
                toggleMic: { toggledMic += 1 },
                showDish: { showed += 1 },
                scanAgain: { scanned += 1 }
            )
        )
        let menu = try XCTUnwrap(delegate.applicationDockMenu(NSApplication.shared))
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Den", "Reconnect Den", "Stop streaming", "Mute Microphone", "Show Dish", "Scan Again"])
        for item in menu.items where item.isEnabled {
            _ = item.target?.perform(item.action, with: item)
        }
        XCTAssertEqual(reconnected, ["pc1"])
        XCTAssertEqual([stopped, toggledMic, showed, scanned], [1, 1, 1, 1])
    }

    func testDisplayMetricsMonitorInstallsIdempotentlyWithoutLeakingObservers() async {
        let center = NotificationCenter()
        let monitor = DisplayMetricsMonitor()
        defer { monitor.stop() }
        var updates = 0
        for _ in 0 ..< 5 {
            monitor.install(center: center) {
                updates += 1
            }
        }
        XCTAssertEqual(updates, 5, "Each install refreshes metrics once immediately")
        XCTAssertTrue(monitor.isObserving)

        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(updates, 6, "Re-installing must not register duplicate NotificationCenter observers")

        monitor.stop()
        XCTAssertFalse(monitor.isObserving)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(updates, 6, "Stopping removes the observer cleanly")
    }
}

/// Counts the announcements instead of posting them.
private final class RecordingAnnouncer: BackgroundAnnouncing {
    private(set) var announcements = 0

    func announce() {
        announcements += 1
    }
}

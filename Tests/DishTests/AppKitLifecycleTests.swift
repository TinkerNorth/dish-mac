// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Combine
import XCTest
@testable import Dish

final class AppKitLifecycleTests: XCTestCase {

    private var workspace: NotificationCenter!
    private var bag: Set<AnyCancellable>!

    override func setUp() {
        super.setUp()
        workspace = NotificationCenter()
        bag = []
    }

    private func count(_ publisher: AnyPublisher<Void, Never>) -> () -> Int {
        var fired = 0
        publisher.sink { fired += 1 }.store(in: &bag)
        return { fired }
    }

    func testWorkspaceSleepFiresWillSleep() {
        let signals = appKitLifecycleSignals(workspace: workspace)
        let willSleep = count(signals.willSleep)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(willSleep(), 1)
    }

    func testWorkspaceWakeFiresDidWake() {
        let signals = appKitLifecycleSignals(workspace: workspace)
        let didWake = count(signals.didWake)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(didWake(), 1)
    }

    func testEachSignalListensToItsOwnNotificationOnly() {
        let signals = appKitLifecycleSignals(workspace: workspace)
        let willSleep = count(signals.willSleep)
        let didWake = count(signals.didWake)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(willSleep(), 0)
        XCTAssertEqual(didWake(), 1)
    }

    func testAnotherAppComingToTheFrontIsNotASignal() {
        let signals = appKitLifecycleSignals(workspace: workspace)
        let willSleep = count(signals.willSleep)
        let didWake = count(signals.didWake)
        workspace.post(name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        XCTAssertEqual(willSleep(), 0, "input keeps flowing in the background, so nothing is released")
        XCTAssertEqual(didWake(), 0)
    }

    func testTheAppQuittingFiresWillTerminateFromTheApplicationsCenter() {
        let application = NotificationCenter()
        let signals = appKitLifecycleSignals(workspace: workspace, application: application)
        let willTerminate = count(signals.willTerminate)
        workspace.post(name: NSApplication.willTerminateNotification, object: nil)
        XCTAssertEqual(willTerminate(), 0, "the workspace never posts it")
        application.post(name: NSApplication.willTerminateNotification, object: nil)
        XCTAssertEqual(willTerminate(), 1)
    }

    func testDidBecomeActiveNotificationFiresFromApplicationsCenter() {
        let application = NotificationCenter()
        let signals = appKitLifecycleSignals(workspace: workspace, application: application)
        let didBecomeActive = count(signals.didBecomeActive)
        workspace.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(didBecomeActive(), 0, "workspace never posts app activation")
        application.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(didBecomeActive(), 1)
    }

    func testDidResignActiveNotificationFiresFromApplicationsCenter() {
        let application = NotificationCenter()
        let signals = appKitLifecycleSignals(workspace: workspace, application: application)
        let didResignActive = count(signals.didResignActive)
        workspace.post(name: NSApplication.didResignActiveNotification, object: nil)
        XCTAssertEqual(didResignActive(), 0, "workspace never posts app deactivation")
        application.post(name: NSApplication.didResignActiveNotification, object: nil)
        XCTAssertEqual(didResignActive(), 1)
    }

    @MainActor
    func testDidMiniaturizeSkipsWhenAnotherMainWindowRemainsVisible() {
        @MainActor
        final class VisibilityFlag {
            var visible = true
        }
        let application = NotificationCenter()
        let flag = VisibilityFlag()
        let signals = appKitLifecycleSignals(
            workspace: workspace,
            application: application,
            hasVisibleMainWindow: { flag.visible }
        )
        let miniaturized = count(signals.didMiniaturize)

        application.post(name: NSWindow.didMiniaturizeNotification, object: nil)
        XCTAssertEqual(miniaturized(), 0, "another visible main window keeps the app active")

        flag.visible = false
        application.post(name: NSWindow.didMiniaturizeNotification, object: nil)
        XCTAssertEqual(miniaturized(), 1, "fires once no visible main window remains")
    }
}

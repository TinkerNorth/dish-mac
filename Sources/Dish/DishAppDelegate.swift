// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine

/// The close-to-background, Dock menu/reopen, and live-Quit confirmation rules at the AppKit seam (D-71).
@MainActor
final class DishAppDelegate: NSObject, NSApplicationDelegate {
    struct LifecycleHooks {
        var liveStreamNames: @MainActor () -> [String] = { [] }
        var holdsActivePlayOrSound: @MainActor () -> Bool = { false }
        var needsScreenQuitFlush: @MainActor () -> Bool = { false }
        var flushScreenOnQuit: (@MainActor () async -> Void)?
        var stopStreaming: @MainActor () -> Void = {}
        var reopenMainWindow: (@MainActor () -> Void)?
    }

    private var background: BackgroundPreferenceStore?
    private var announcer: (any BackgroundAnnouncing)?
    private var lifecycle = LifecycleHooks()
    private var dockState: (@MainActor () -> DockMenuState)?
    private var dockActions: DockMenuController.Actions?
    private var dockMenuController: DockMenuController?

    func bind(
        background: BackgroundPreferenceStore,
        announcer: any BackgroundAnnouncing,
        lifecycle: LifecycleHooks = LifecycleHooks(),
        dockState: (@MainActor () -> DockMenuState)? = nil,
        dockActions: DockMenuController.Actions? = nil
    ) {
        self.background = background
        self.announcer = announcer
        self.lifecycle = lifecycle
        self.dockState = dockState
        self.dockActions = dockActions
    }

    func applicationDockMenu(_: NSApplication) -> NSMenu? {
        guard let dockState, let dockActions else { return nil }
        let controller = dockMenuController ?? DockMenuController()
        dockMenuController = controller
        return controller.buildMenu(state: dockState(), actions: dockActions)
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            lifecycle.reopenMainWindow?()
        } else {
            activateDish()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        if lifecycle.holdsActivePlayOrSound() {
            return false
        }
        guard let background else { return true }
        let action = decideWindowCloseAction(backgroundEnabled: background.state.runInBackground, trayAvailable: true)
        if shouldAnnounceBackground(action, alreadyAnnounced: background.state.noticeShown) {
            announcer?.announce()
            background.setNoticeShown(true)
        }
        return action == .quit
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let liveNames = lifecycle.liveStreamNames()
        if !liveNames.isEmpty {
            let words = L10n.app
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = words.quitWhileStreamingTitle
            alert.informativeText = liveNames.count == 1
                ? words.quitWhileStreamingSingle(liveNames[0])
                : words.quitWhileStreamingMany(liveNames.count)
            alert.addButton(withTitle: words.quit)
            alert.addButton(withTitle: words.cancel)
            guard alert.runModal() == .alertFirstButtonReturn else {
                return .terminateCancel
            }
            lifecycle.stopStreaming()
        }
        guard lifecycle.needsScreenQuitFlush(), let flush = lifecycle.flushScreenOnQuit else {
            return .terminateNow
        }
        var replied = false
        let finishQuit: @MainActor () -> Void = {
            guard !replied else { return }
            replied = true
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            await flush()
            finishQuit()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            finishQuit()
        }
        return .terminateLater
    }
}

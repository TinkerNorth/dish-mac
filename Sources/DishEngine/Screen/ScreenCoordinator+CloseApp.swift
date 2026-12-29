// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// App close, D-96 force close escalation, and transient Sound off banner tracking.
package extension ScreenCoordinator {

    /// Politely ask a running app on the PC to close (`DELETE /api/screen/apps/{id}`).
    func closeApp(connectionId id: String, appId: String, appName: String) async {
        await performCloseApp(connectionId: id, appId: appId, appName: appName, force: false)
    }

    /// Force-close a running app on the PC after the 8 s grace period (`DELETE /api/screen/apps/{id}?force=true`).
    func forceCloseApp(connectionId id: String, appId: String, appName: String) async {
        await performCloseApp(connectionId: id, appId: appId, appName: appName, force: true)
    }

    /// Dismiss the persistent `{App} is still running.` banner without forcing close.
    func dismissStillRunning(connectionId id: String) {
        if var snap = snapshots[id], snap.stillRunningAppId != nil || snap.stillRunningAppName != nil {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snapshots[id] = snap
            updatePlayWindowAndMenuBar()
        }
    }

    internal func armSoundOffBanner(for id: String, now: Date = Date()) {
        soundOffBannerTimers[id] = now
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.soundOffBannerActive = true
        snapshots[id] = snap
    }

    internal func reconcileSoundOffBanner(state: ScreenStateResponse, for id: String, into snap: inout PcScreenSnapshot) {
        let previous = lastObservedAudioRoute[id].flatMap(\.self)
        let current = state.audio.route
        lastObservedAudioRoute[id] = current
        if current == .off, previous != .off {
            soundOffBannerTimers[id] = Date()
            snap.soundOffBannerActive = true
        } else if current != .off {
            soundOffBannerTimers.removeValue(forKey: id)
            snap.soundOffBannerActive = false
        }
    }

    internal func reconcileClosingTracker(state: ScreenStateResponse, for id: String, into snap: inout PcScreenSnapshot) {
        if let stillId = snap.stillRunningAppId {
            let app = state.apps.first(where: { $0.id == stillId })
            if app == nil || app?.running == false {
                snap.stillRunningAppId = nil
                snap.stillRunningAppName = nil
            }
        }
        if closingTrackers[id] == nil,
           let reported = state.apps.first(where: { $0.closeState == .stillRunning && $0.running })
        {
            snap.stillRunningAppId = reported.id
            snap.stillRunningAppName = reported.name
        }
        guard var tracker = closingTrackers[id] else { return }
        let app = state.apps.first(where: { $0.id == tracker.appId })
        if app?.closeState == .stillRunning {
            closingTrackers.removeValue(forKey: id)
            snap.closingAppId = nil
            snap.stillRunningAppId = tracker.appId
            snap.stillRunningAppName = tracker.appName
            return
        }
        if app?.closing == true || app?.closeState == .closing {
            tracker.sawClosingTrue = true
            closingTrackers[id] = tracker
            snap.closingAppId = tracker.appId
            return
        }
        guard tracker.sawClosingTrue || tracker.deleteCompleted else {
            snap.closingAppId = tracker.appId
            return
        }
        closingTrackers.removeValue(forKey: id)
        snap.closingAppId = nil
        if app == nil || app?.running == false {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
        } else {
            snap.stillRunningAppId = tracker.appId
            snap.stillRunningAppName = tracker.appName
        }
    }

    private func performCloseApp(connectionId id: String, appId: String, appName: String, force: Bool) async {
        closingTrackers[id] = ClosingAppTracker(
            appId: appId,
            appName: appName,
            startedAt: Date(),
            sawClosingTrue: false,
            deleteCompleted: false
        )
        if var snap = snapshots[id] {
            snap.closingAppId = appId
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snapshots[id] = snap
        }
        updatePlayWindowAndMenuBar()
        guard let reply = await wifi.closeScreenApp(for: id, appId: appId, force: force) else {
            closingTrackers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.closingAppId = nil
                snapshots[id] = snap
            }
            updatePlayWindowAndMenuBar()
            return
        }
        if var tracker = closingTrackers[id], tracker.appId == appId {
            tracker.deleteCompleted = true
            closingTrackers[id] = tracker
        }
        if let state = reply.state {
            await applyState(state, for: id)
        } else {
            closingTrackers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.closingAppId = nil
                snapshots[id] = snap
            }
            if reply.httpStatus == 403, isScreenNotGrantedError(code: reply.code, error: reply.error) {
                wifi.store.markScreenRevoked(for: id)
                refreshRememberedGrants()
                if let conn = wifi.connections[id] {
                    syncAccess(for: id, conn: conn)
                }
            }
            updatePlayWindowAndMenuBar()
        }
    }
}

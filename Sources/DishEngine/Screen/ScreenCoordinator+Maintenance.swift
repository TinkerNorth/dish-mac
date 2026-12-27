// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

// MARK: - ScreenCoordinator Maintenance & Timers

extension ScreenCoordinator {

    static let closeGraceSeconds: TimeInterval = 8.0

    func startMaintenanceLoop() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                maintenanceTick()
            }
        }
    }

    func maintenanceTick(now: Date = Date()) {
        pruneExpiredLocalEndings(now: now)
        let escalated = escalateTimedOutCloses(now: now)
        let clearedBanners = clearTransientBanners(now: now)
        let published = frameMailbox.publishedCount
        if published != lastObservedPublishedFrames {
            lastObservedPublishedFrames = published
            displayWake.noteFrameChanged()
        }
        displayWake.evaluate()
        if activeSession != nil || escalated || clearedBanners {
            updatePlayWindowAndMenuBar()
        }
        if let pending = pendingTilePress, let conn = wifi.connections[pending.connectionId], conn.state == .idle || conn.state == .stale {
            pendingTilePress = nil
            updatePendingTileState(connectionId: pending.connectionId, appId: nil)
        }
    }

    private func pruneExpiredLocalEndings(now: Date) {
        for (id, recordedAt) in localEndingTimers where now.timeIntervalSince(recordedAt) >= 600 {
            localEndingTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.localEnding = nil
                snapshots[id] = snap
            }
        }
        if let toastAt = pendingSoundEndedToastAt, now.timeIntervalSince(toastAt) >= 600 {
            pendingSoundEndedToast = nil
            pendingSoundEndedToastAt = nil
        }
    }

    /// D-96: after 8 s of waiting on graceful close, surface `Force close` until dismissed/forced/exited.
    private func escalateTimedOutCloses(now: Date) -> Bool {
        var changed = false
        for (id, tracker) in closingTrackers where now.timeIntervalSince(tracker.startedAt) >= Self.closeGraceSeconds {
            closingTrackers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.closingAppId = nil
                snap.stillRunningAppId = tracker.appId
                snap.stillRunningAppName = tracker.appName
                snapshots[id] = snap
                changed = true
            }
        }
        return changed
    }

    private func clearTransientBanners(now: Date) -> Bool {
        var changed = false
        for (id, startedAt) in couldntPlaySoundTimers where now.timeIntervalSince(startedAt) >= 3.0 {
            couldntPlaySoundTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.couldntPlaySound = false
                snapshots[id] = snap
                changed = true
            }
        }
        for (id, startedAt) in soundOffBannerTimers where now.timeIntervalSince(startedAt) >= 3.0 {
            soundOffBannerTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.soundOffBannerActive = false
                snapshots[id] = snap
                changed = true
            }
        }
        return changed
    }
}

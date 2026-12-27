// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Screen-stream launch, live mid-stream `/resume` + RTSP `ANNOUNCE` reconfiguration
/// (D-103 Fast Path 3), leave-stream teardown, and remote app cancel (`/cancel`).
extension MoonlightConnectionManager {

    /// Opens a full RTP video + audio stream on a Moonlight / Sunshine / Apollo /
    /// Vibepollo / Wolf / Punktfunk host into `frameMailbox` (works with 0..4 controllers).
    /// When a pad-only 720p30 session is already live on `hostId`, seamlessly renegotiates
    /// via `/resume` + RTSP `ANNOUNCE` with the full-resolution `config`.
    func startScreenStream(
        hostId: String,
        appId: String,
        appName: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) {
        userDisconnectedHostIds.remove(hostId)
        rememberApp(hostId: hostId, appId: appId, appName: appName)
        activeScreenHostId = hostId
        pendingScreenConfig = config
        pendingScreenMailbox = frameMailbox
        if let existing = connections[hostId], existing.isStreaming, existing.mediaSession == nil {
            pendingRenegotiateHostId = hostId
        }
        converge()
    }

    /// D-103 Fast Path 3: live mid-stream reconfiguration on Moonlight / Sunshine /
    /// Apollo / Vibepollo hosts via seamless `/resume` + RTSP `ANNOUNCE` reconnect
    /// without `/cancel`ing the running game. Returns `true` when streaming resumed cleanly.
    func reconfigureScreenStream(
        hostId: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) async -> Bool {
        activeScreenHostId = hostId
        pendingScreenConfig = config
        pendingScreenMailbox = frameMailbox
        pendingRenegotiateHostId = hostId
        converge()
        await awaitQuiet()
        guard let conn = connections[hostId] else { return false }
        return conn.isStreaming && conn.mediaSession != nil
    }

    /// Stops the active Moonlight Play Window video + audio stream (`Leave stream`),
    /// preserving the running game on the PC so the user can resume later.
    func stopScreenStream(hostId: String) {
        if activeScreenHostId == hostId {
            activeScreenHostId = nil
            pendingScreenConfig = nil
            pendingScreenMailbox = nil
        }
        if pendingRenegotiateHostId == hostId {
            pendingRenegotiateHostId = nil
        }
        attempts[hostId]?.preserveAppOnTeardown = true
        connections[hostId]?.attachMediaSession(nil)
        converge()
    }

    /// Closes the running app on a Moonlight host (`/cancel`) and tears down the stream (D-96).
    func cancelActiveApp(hostId: String) async {
        if activeScreenHostId == hostId {
            activeScreenHostId = nil
            pendingScreenConfig = nil
            pendingScreenMailbox = nil
        }
        if pendingRenegotiateHostId == hostId {
            pendingRenegotiateHostId = nil
        }
        guard let host = hostFor(hostId) else { return }
        serialized { [weak self] in
            await self?.quitNow(host)
        }
        await awaitQuiet()
    }
}

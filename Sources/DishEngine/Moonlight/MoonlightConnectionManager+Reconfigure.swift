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
        if let existing = connections[hostId] {
            let currentAppId = attempts[hostId]?.appId ?? existing.sessionAppId ?? ""
            let appChanged = !appId.isEmpty && !currentAppId.isEmpty && appId != currentAppId
            if (existing.isStreaming && existing.mediaSession == nil) || (existing.hasSession && appChanged) {
                pendingRenegotiateHostId = hostId
            }
        }
        converge()
    }

    /// Renegotiates a live Moonlight stream: cancels and launches fresh when switching
    /// to a different app, or preserves the running app and tries `/resume` (with
    /// `/launch` fallback) when reconfiguring stream parameters on the same app.
    func renegotiateHostStream(_ conn: MoonlightConnection, host: MoonlightHost, pads: [MoonlightPadRequest]) async {
        let priorAppId = attempts[host.id]?.appId ?? conn.sessionAppId ?? ""
        let priorAppName = attempts[host.id]?.appName ?? conn.sessionAppName ?? ""
        let desiredAppId = store.host(id: host.id)?.lastAppId ?? ""
        let isAppSwitch = !desiredAppId.isEmpty && !priorAppId.isEmpty && desiredAppId != priorAppId

        if isAppSwitch {
            if conn.hasSession {
                attempts[host.id]?.launched = false
                attempts[host.id]?.preserveAppOnTeardown = true
                await run(conn.apply(.stopRequested), on: conn)
                _ = await cancelHostApp(host)
            }
            placePads(conn, host, pads)
            attempts[host.id] = MoonlightSessionAttempt()
            await run(conn.apply(.startRequested), on: conn)
            return
        }

        if conn.hasSession {
            attempts[host.id]?.preserveAppOnTeardown = true
            await run(conn.apply(.stopRequested), on: conn)
        }
        placePads(conn, host, pads)
        let fresh = MoonlightSessionAttempt()
        fresh.preferResume = !priorAppId.isEmpty
        if !priorAppId.isEmpty {
            fresh.appId = priorAppId
            fresh.appName = priorAppName
            fresh.rikey = random(Self.rikeyLength)
            fresh.rikeyId = Self.rikeyId(from: random(4))
        }
        attempts[host.id] = fresh
        await run(conn.apply(.startRequested), on: conn)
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

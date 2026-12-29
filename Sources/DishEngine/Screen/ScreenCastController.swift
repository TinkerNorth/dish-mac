// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Owns Chromecast target discovery polling (2 s `MainActorTicker`), `404 unknownTarget`
/// eviction, and Cast receiver telemetry HUD mode (`POST /api/screen/overlay`, D-109).
@MainActor
package final class ScreenCastController {

    private static let targetsPollIntervalSeconds: TimeInterval = 2.0

    private let restGateway: any ScreenRestGateway
    private let ticker: any MainActorTicker
    private var targetsPollHandle: (any TickerHandle)?
    private var targetsPollConnectionId: String?

    package init(
        restGateway: any ScreenRestGateway,
        ticker: any MainActorTicker = TimerTicker()
    ) {
        self.restGateway = restGateway
        self.ticker = ticker
    }

    package func stop() {
        targetsPollHandle?.cancel()
        targetsPollHandle = nil
        targetsPollConnectionId = nil
    }

    /// Start or stop the 2 s Cast targets poll while a PC's `Show on` picker is open.
    package func setTargetsPolling(
        connectionId id: String?,
        onTargetsUpdated: @escaping @MainActor (String, ScreenTargetsResponse) -> Void
    ) {
        guard targetsPollConnectionId != id else { return }
        targetsPollHandle?.cancel()
        targetsPollHandle = nil
        targetsPollConnectionId = id
        guard let id else { return }
        Task { @MainActor [weak self] in
            await self?.refreshTargetsNow(for: id, onTargetsUpdated: onTargetsUpdated)
        }
        targetsPollHandle = ticker.scheduleRepeating(every: Self.targetsPollIntervalSeconds) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refreshTargetsNow(for: id, onTargetsUpdated: onTargetsUpdated)
            }
        }
    }

    /// Immediately refreshes Cast targets once (used on picker open & `404 unknownTarget` recovery).
    package func refreshTargetsNow(
        for id: String,
        onTargetsUpdated: @escaping @MainActor (String, ScreenTargetsResponse) -> Void
    ) async {
        guard let reply = await restGateway.fetchScreenTargets(for: id), let body = reply.response else { return }
        onTargetsUpdated(id, body)
    }

    /// Controls the Chromecast receiver telemetry HUD (`POST /api/screen/overlay`).
    package func setCastOverlay(connectionId id: String, mode: ScreenCastOverlayMode) async -> Bool {
        await restGateway.setScreenOverlay(for: id, mode: mode)
    }

    /// Evicts a disappeared Cast target from `snap` and emits `CastTargetGoneNotice`.
    package func evictUnknownCastTarget(
        targetId: String?,
        connectionId id: String,
        snapshot: inout PcScreenSnapshot
    ) -> CastTargetGoneNotice? {
        guard let targetId else { return nil }
        let rawId = targetId.hasPrefix("cast:") ? String(targetId.dropFirst("cast:".count)) : targetId
        let targetName = snapshot.targets.first { $0.id == targetId || $0.id == rawId }?.name ?? ""
        snapshot.targets.removeAll { $0.id == targetId || $0.id == rawId }
        return CastTargetGoneNotice(connectionId: id, targetId: targetId, targetName: targetName)
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Combine
import DishCore
import DishEngine
import Foundation

/// Pure trouble-only Dock badge policy: returns `"!"` strictly when the main
/// window is hidden AND either a live streaming session has trouble or a
/// required update is waiting. Healthy streaming is never badged.
func dockBadgeLabel(_ snapshot: LiveHealthSnapshot) -> String? {
    guard !snapshot.windowVisible else { return nil }
    let hasRequiredUpdate = snapshot.update.phase == .available && snapshot.update.required
    let hasLiveTrouble = snapshot.connections.contains { conn in
        switch conn.live {
        case .unstable: true
        case .connecting: snapshot.boundConnectionIds.contains(conn.id) || !conn.boundSlotIds.isEmpty
        case .connected, .found, .stale, .saved, .ready: false
        }
    }
    return (hasLiveTrouble || hasRequiredUpdate) ? "!" : nil
}

func dockBadgeLabel(
    windowVisible: Bool,
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    update: UpdateStatus
) -> String? {
    dockBadgeLabel(LiveHealthSnapshot(windowVisible: windowVisible, connections: connections, slots: slots, update: update))
}

/// Applies the trouble-only Dock badge to `NSApplication.shared.dockTile` while
/// Dish runs in the background, clearing immediately to `nil` when healthy or visible.
@MainActor
final class DockBadgeController {
    private let applyBadge: @MainActor (String?) -> Void
    private var currentLabel: String?
    private var cancellable: AnyCancellable?

    init(applyBadge: (@MainActor (String?) -> Void)? = nil) {
        self.applyBadge = applyBadge ?? { label in
            guard Bundle.main.bundleURL.pathExtension == "app",
                  Bundle.main.bundleIdentifier != "com.tinkernorth.dish.mac.launch-smoke" else { return }
            NSApplication.shared.dockTile.badgeLabel = label
        }
    }

    func bind(health: AnyPublisher<LiveHealthSnapshot, Never>) {
        cancellable = health.sink { [weak self] snapshot in
            self?.update(snapshot)
        }
    }

    func update(_ snapshot: LiveHealthSnapshot) {
        let next = dockBadgeLabel(snapshot)
        guard next != currentLabel else { return }
        currentLabel = next
        applyBadge(next)
    }

    func clear() {
        guard currentLabel != nil else { return }
        currentLabel = nil
        applyBadge(nil)
    }
}

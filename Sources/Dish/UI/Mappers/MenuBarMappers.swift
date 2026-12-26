// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Dynamic monochrome `MenuBarExtra` icon and VoiceOver label (D-79).
struct MenuBarIconState: Equatable {
    let symbolName: String
    let accessibilityLabel: String
}

func menuBarIconState(
    health: LiveHealthSnapshot,
    words: L10n = .app
) -> MenuBarIconState {
    let active = health.connections.filter { conn in
        switch conn.live {
        case .connected, .unstable: true
        case .connecting: health.boundConnectionIds.contains(conn.id) || !conn.boundSlotIds.isEmpty
        case .found, .stale, .saved, .ready: false
        }
    }
    if active.contains(where: { $0.live == .unstable || $0.live == .connecting }) {
        return MenuBarIconState(symbolName: "exclamationmark.triangle.fill", accessibilityLabel: words.menuBarTroubleLabel)
    }
    if !active.isEmpty {
        return MenuBarIconState(symbolName: "gamecontroller.fill", accessibilityLabel: words.menuBarStreamingLabel)
    }
    return MenuBarIconState(symbolName: "gamecontroller", accessibilityLabel: words.appName)
}

func menuBarIconState(
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    words: L10n = .app
) -> MenuBarIconState {
    menuBarIconState(
        health: LiveHealthSnapshot(windowVisible: false, connections: connections, slots: slots, update: UpdateStatus()),
        words: words
    )
}

/// One session-scoped PC submenu in `MenuBarExtra` (D-50: zero card-editing commands).
struct MenuBarSessionItem: Equatable, Identifiable {
    let id: String
    let label: String
    let reconnectTitle: String?
    let disconnectTitle: String
    let showPcTitle: String
}

/// Session-scoped state for `MenuBarMenu` (D-50, D-72, D-79, D-94).
struct MenuBarState: Equatable {
    let headline: String
    let showsStopStreaming: Bool
    let sessions: [MenuBarSessionItem]
    let soundAloneStatus: String?
    let soundAloneConnectionId: String?
    let stopSoundTitle: String?
    let micToggleTitle: String?
    let showsScanAgain: Bool
    let scanEnabled: Bool
}

func menuBarState(
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    mic: MicIndicatorState = .hidden,
    isScanning: Bool = false,
    canScan: Bool = true,
    soundAlone: MenuBarSoundFacts = MenuBarSoundFacts(),
    words: L10n = .app
) -> MenuBarState {
    let live = slots.contains { slot in
        guard let id = slot.boundConnectionId, let conn = connections.first(where: { $0.id == id }) else { return false }
        return conn.live == .connected || conn.live == .unstable
    }
    let sorted = activeSessions(connections: connections, slots: slots).sorted(by: worstSessionFirst)
    let sessionItems = sorted.map { conn in
        let trouble = conn.live == .unstable || conn.live == .connecting
        let status = sessionStatusLabel(conn.live, words: words)
        return MenuBarSessionItem(
            id: conn.id,
            label: "\(connectionTitle(conn)) · \(status)",
            reconnectTitle: trouble ? words.reconnectMenu : nil,
            disconnectTitle: words.disconnectMenu,
            showPcTitle: words.showPcMenu
        )
    }
    let micTitle: String? = switch mic {
    case .hidden: nil
    case .live: words.muteMicrophoneMenu
    case .muted: words.unmuteMicrophoneMenu
    }
    let soundStatus: String? = if soundAlone.isHoldingSoundAlone, let pcName = soundAlone.pcName, !pcName.isEmpty {
        words.soundOnPc(pcName)
    } else {
        nil
    }
    let stopSoundTitle: String? = soundAlone.isHoldingSoundAlone && soundAlone.connectionId != nil
        ? words.stopPlayingTheSoundMenu
        : nil
    return MenuBarState(
        headline: dashboardStatusText(connections, words: words),
        showsStopStreaming: live || !sorted.isEmpty,
        sessions: sessionItems,
        soundAloneStatus: soundStatus,
        soundAloneConnectionId: soundAlone.isHoldingSoundAlone ? soundAlone.connectionId : nil,
        stopSoundTitle: stopSoundTitle,
        micToggleTitle: micTitle,
        showsScanAgain: !live && sorted.isEmpty,
        scanEnabled: canScan && !isScanning
    )
}

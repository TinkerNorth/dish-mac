// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Pure Dock icon menu state (`applicationDockMenu`, D-71, D-94).
struct DockMenuReconnectItem: Equatable, Identifiable {
    let id: String
    let title: String
}

struct DockMenuState: Equatable {
    let statusSummary: String
    let troubledReconnects: [DockMenuReconnectItem]
    let stopStreamingTitle: String?
    let soundAloneStatus: String?
    let soundAloneConnectionId: String?
    let stopSoundTitle: String?
    let micToggleTitle: String?
    let showDishTitle: String
    let scanAgainTitle: String
    let scanEnabled: Bool

    init(
        statusSummary: String,
        troubledReconnects: [DockMenuReconnectItem],
        stopStreamingTitle: String?,
        soundAloneStatus: String? = nil,
        soundAloneConnectionId: String? = nil,
        stopSoundTitle: String? = nil,
        micToggleTitle: String?,
        showDishTitle: String,
        scanAgainTitle: String,
        scanEnabled: Bool
    ) {
        self.statusSummary = statusSummary
        self.troubledReconnects = troubledReconnects
        self.stopStreamingTitle = stopStreamingTitle
        self.soundAloneStatus = soundAloneStatus
        self.soundAloneConnectionId = soundAloneConnectionId
        self.stopSoundTitle = stopSoundTitle
        self.micToggleTitle = micToggleTitle
        self.showDishTitle = showDishTitle
        self.scanAgainTitle = scanAgainTitle
        self.scanEnabled = scanEnabled
    }
}

func dockMenuState(
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    mic: MicIndicatorState = .hidden,
    isScanning: Bool = false,
    canScan: Bool = true,
    soundAlone: MenuBarSoundFacts = MenuBarSoundFacts(),
    words: L10n = .app
) -> DockMenuState {
    let sorted = activeSessions(connections: connections, slots: slots).sorted(by: worstSessionFirst)
    let troubled = sorted
        .filter { $0.live == .unstable || $0.live == .connecting }
        .map { DockMenuReconnectItem(id: $0.id, title: words.reconnectPcMenu(connectionTitle($0))) }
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
    return DockMenuState(
        statusSummary: dashboardStatusText(connections, words: words),
        troubledReconnects: troubled,
        stopStreamingTitle: sorted.isEmpty ? nil : words.stopStreaming,
        soundAloneStatus: soundStatus,
        soundAloneConnectionId: soundAlone.isHoldingSoundAlone ? soundAlone.connectionId : nil,
        stopSoundTitle: stopSoundTitle,
        micToggleTitle: micTitle,
        showDishTitle: words.showDish,
        scanAgainTitle: words.scanAgainMenu,
        scanEnabled: canScan && !isScanning
    )
}

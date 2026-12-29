// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Visual model for the Protocol 8 multi-stream join prompt popover (D-106).
struct MultiStreamJoinVisual: Equatable {
    let title: String
    let subtitle: String
    let watchTogetherTitle: String
    let watchTogetherDetail: String
    let gamepadNote: String?
    let canCreateVirtual: Bool
    let ownVirtualTitle: String
    let ownVirtualDetail: String
    let windowsFocusNote: String?
    let canTakeOver: Bool
    let takeOverTitle: String
    let cancelTitle: String
}

/// Visual model for one viewer row in the Admin Roster popover (D-106).
struct MultiStreamRosterRowVisual: Equatable, Identifiable {
    let id: UInt32
    let deviceName: String
    let detailLine: String
    let policyLabel: String
    let policySymbolName: String
    let policyTint: Color
    let nextPolicyMode: StreamInputControlMode
    let adminBadge: String?
    let canManage: Bool
    let removeLabel: String
}

/// Visual model for the Admin Roster popover inside the Play Command Overlay (D-106).
struct MultiStreamRosterVisual: Equatable {
    let title: String
    let emptyText: String
    let rows: [MultiStreamRosterRowVisual]
    let panicMuteActive: Bool
    let panicMuteTitle: String
    let panicMuteTint: Color?
    let panicMuteNote: String?
}

/// Visual badge shown in the Play Command Overlay top bar for Protocol 8 input policy.
struct PlayInputPolicyBadgeVisual: Equatable {
    let text: String
    let symbolName: String
    let tone: Color
}

/// Visual option for the live Display Switcher inside the Play Command Overlay.
struct PlayDisplaySwitchItem: Equatable, Identifiable {
    let id: String
    let label: String
    let isActive: Bool
}

func multiStreamJoinVisual(prompt: MultiStreamJoinPrompt, words: L10n = .app) -> MultiStreamJoinVisual {
    let displayLabel = prompt.activeDisplayName.isEmpty ? words.physicalMonitor : prompt.activeDisplayName
    return MultiStreamJoinVisual(
        title: words.multiStreamJoinTitle(prompt.pcName),
        subtitle: words.multiStreamJoinSubtitle(prompt.activeStreams, max(1, prompt.maxStreams)),
        watchTogetherTitle: words.multiStreamWatchTogether,
        watchTogetherDetail: words.multiStreamWatchTogetherDetail(displayLabel),
        gamepadNote: prompt.hasBoundGamepad ? words.multiStreamWatchTogetherGamepadNote : nil,
        canCreateVirtual: prompt.canCreateVirtual,
        ownVirtualTitle: words.multiStreamOwnVirtualScreen,
        ownVirtualDetail: words.multiStreamOwnVirtualScreenDetail,
        windowsFocusNote: prompt.anotherScreenInteractive ? words.multiStreamWindowsFocusNote : nil,
        canTakeOver: prompt.canTakeOver,
        takeOverTitle: words.multiStreamTakeOverScreen,
        cancelTitle: words.cancel
    )
}

func playInputPolicyBadge(facts: PlayWindowFacts, words: L10n = .app) -> PlayInputPolicyBadgeVisual? {
    guard !facts.isMoonlight, let mode = facts.inputControlMode else { return nil }
    let base = inputPolicyLabel(mode, words: words)
    let text: String = if let slot = facts.playerSlot, slot > 0 {
        "\(base) · \(words.inputPolicyPlayerBadge(slot))"
    } else {
        base
    }
    return PlayInputPolicyBadgeVisual(
        text: text,
        symbolName: inputPolicySymbol(mode),
        tone: inputPolicyTone(mode)
    )
}

func playDisplaySwitchItems(facts: PlayWindowFacts, words: L10n = .app) -> [PlayDisplaySwitchItem] {
    guard !facts.isMoonlight, facts.displays.count > 1 else { return [] }
    return facts.displays.map { display in
        let name = display.name.isEmpty
            ? (display.isVirtual ? words.virtualDisplay : words.physicalMonitor)
            : display.name
        let res = display.width > 0 && display.height > 0
            ? " · \(display.width)×\(display.height)"
            : ""
        return PlayDisplaySwitchItem(
            id: display.id,
            label: "\(name)\(res)",
            isActive: display.id == facts.activeDisplayId
        )
    }
}

func multiStreamRosterVisual(facts: PlayWindowFacts, words: L10n = .app) -> MultiStreamRosterVisual {
    let rows = facts.roster.map { entry -> MultiStreamRosterRowVisual in
        let displayLabel = entry.displayName.isEmpty
            ? (entry.isVirtualDisplay ? words.virtualDisplay : words.physicalMonitor)
            : entry.displayName
        var parts = [displayLabel]
        if entry.width > 0, entry.height > 0, entry.fps > 0 {
            parts.append("\(entry.width)×\(entry.height) \(entry.fps) fps")
        }
        if let slot = entry.playerSlot, slot > 0 {
            parts.append(words.inputPolicyPlayerBadge(slot))
        }
        return MultiStreamRosterRowVisual(
            id: entry.streamId,
            deviceName: entry.deviceName.isEmpty ? entry.deviceId : entry.deviceName,
            detailLine: parts.joined(separator: " · "),
            policyLabel: inputPolicyLabel(entry.inputMode, words: words),
            policySymbolName: inputPolicySymbol(entry.inputMode),
            policyTint: inputPolicyTone(entry.inputMode),
            nextPolicyMode: entry.inputMode.nextCycle,
            adminBadge: entry.isAdmin ? words.rosterAdminBadge : nil,
            canManage: !entry.isSelf,
            removeLabel: words.rosterRemoveViewer
        )
    }
    let panic = facts.panicMuteActive
    return MultiStreamRosterVisual(
        title: words.rosterTitle,
        emptyText: words.rosterEmpty,
        rows: rows,
        panicMuteActive: panic,
        panicMuteTitle: panic ? words.rosterResumeGuestInput : words.rosterPauseGuestInput,
        panicMuteTint: panic ? DishTheme.warning : nil,
        panicMuteNote: panic ? words.rosterGuestInputPausedNote : nil
    )
}

func inputPolicyLabel(_ mode: StreamInputControlMode, words: L10n = .app) -> String {
    switch mode {
    case .interactive: words.inputPolicyInteractive
    case .gamepadOnly: words.inputPolicyGamepadOnly
    case .viewOnly: words.inputPolicyViewOnly
    }
}

func inputPolicySymbol(_ mode: StreamInputControlMode) -> String {
    switch mode {
    case .interactive: "keyboard"
    case .gamepadOnly: "gamecontroller"
    case .viewOnly: "eye"
    }
}

func inputPolicyTone(_ mode: StreamInputControlMode) -> Color {
    switch mode {
    case .interactive: DishTheme.primary
    case .gamepadOnly: DishTheme.success
    case .viewOnly: DishTheme.muted
    }
}

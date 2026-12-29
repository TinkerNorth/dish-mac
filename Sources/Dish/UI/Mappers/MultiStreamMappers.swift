// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Unused physical monitor option in the Protocol 8 multi-stream join popover (`MS-MAC-03`).
struct MultiStreamPhysicalChoiceVisual: Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
}

/// Visual model for the Protocol 8 multi-stream join prompt popover (D-106, `ERR-UX-07`).
struct MultiStreamJoinVisual: Equatable {
    let title: String
    let subtitle: String
    let watchTogetherTitle: String
    let watchTogetherDetail: String
    let gamepadNote: String?
    let canCreateVirtual: Bool
    let ownVirtualTitle: String
    let ownVirtualDetail: String
    let virtualUnavailableNote: String?
    let unusedPhysicalOptions: [MultiStreamPhysicalChoiceVisual]
    let windowsFocusNote: String?
    let canTakeOver: Bool
    let takeOverTitle: String
    let cancelTitle: String
}

/// Visual model for an explicit Protocol 8 409/503 conflict banner (`MS-MAC-04`).
struct PlayConflictBannerVisual: Equatable {
    let title: String
    let message: String
    let joinLiveTitle: String?
    let fallbackDisplayId: String?
    let dismissHelp: String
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
    let physicalOptions = prompt.unusedPhysicalDisplays.map { display -> MultiStreamPhysicalChoiceVisual in
        let name = display.name.isEmpty ? words.physicalMonitor : display.name
        return MultiStreamPhysicalChoiceVisual(
            id: display.id,
            title: words.multiStreamStartOnDisplay(name),
            detail: words.multiStreamStartOnDisplayDetail
        )
    }
    let unavailable = prompt.canCreateVirtual
        ? nil
        : multiStreamUnavailableText(
            reason: prompt.virtualUnavailableReason ?? prompt.separateScreenReason,
            words: words
        )
    return MultiStreamJoinVisual(
        title: words.multiStreamJoinTitle(prompt.pcName),
        subtitle: words.multiStreamJoinSubtitle(prompt.activeStreams, max(1, prompt.maxStreams)),
        watchTogetherTitle: words.multiStreamJoinStream,
        watchTogetherDetail: words.multiStreamWatchTogetherDetail(displayLabel),
        gamepadNote: prompt.hasBoundGamepad ? words.multiStreamWatchTogetherGamepadNote : nil,
        canCreateVirtual: prompt.canCreateVirtual,
        ownVirtualTitle: words.multiStreamStartNewScreen,
        ownVirtualDetail: words.multiStreamOwnVirtualScreenDetail,
        virtualUnavailableNote: unavailable,
        unusedPhysicalOptions: physicalOptions,
        windowsFocusNote: prompt.anotherScreenInteractive ? words.multiStreamWindowsFocusNote : nil,
        canTakeOver: prompt.canTakeOver,
        takeOverTitle: words.multiStreamTakeOverScreen,
        cancelTitle: words.cancel
    )
}

func multiStreamUnavailableText(reason: String?, words: L10n = .app) -> String? {
    guard let reason, !reason.isEmpty else { return nil }
    switch reason {
    case "driver_not_installed", "VIRTUAL_DISPLAY_DRIVER_MISSING":
        return words.multiStreamDriverNotInstalled
    case "driver_outdated", "VIRTUAL_DISPLAY_DRIVER_OUTDATED":
        return words.multiStreamDriverOutdated
    case "driver_unhealthy", "VIRTUAL_DISPLAY_DRIVER_UNAVAILABLE":
        return words.multiStreamDriverUnhealthy
    case "limit_reached", "virtual_display_limit_reached", "VIRTUAL_DISPLAY_LIMIT_REACHED":
        return words.multiStreamVirtualLimitReached
    case "encoder_capacity_exhausted", "ENCODER_CAPACITY_EXHAUSTED":
        return words.multiStreamEncoderCapacityExhausted
    case "os_unsupported", "windows_only":
        return words.multiStreamWindowsOnlyVirtual
    case "single_display_only":
        return words.multiStreamSingleDisplayOnly
    case "SESSION_STARTED_BY_OTHER":
        return words.multiStreamSessionStartedByOther
    default:
        return words.multiStreamSeparateScreenUnavailable
    }
}

func playConflictBannerVisual(
    conflict: MultiStreamConflictNotice?,
    pcName: String,
    words: L10n = .app
) -> PlayConflictBannerVisual? {
    guard let conflict else { return nil }
    let detail = multiStreamUnavailableText(reason: conflict.code, words: words)
        ?? (conflict.message.isEmpty ? words.multiStreamVirtualLimitReached : conflict.message)
    return PlayConflictBannerVisual(
        title: words.multiStreamConflictTitle(pcName.isEmpty ? words.play : pcName),
        message: detail,
        joinLiveTitle: conflict.fallbackAttachDisplayId != nil ? words.multiStreamJoinLiveScreen : nil,
        fallbackDisplayId: conflict.fallbackAttachDisplayId,
        dismissHelp: words.close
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

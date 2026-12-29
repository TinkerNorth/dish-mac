// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 8 Multi-Stream join prompt, input policy badges, display switcher,
/// admin roster, and D-99 Play mode switch toast copy (D-106).
extension L10n {

    // MARK: - Join prompt

    func multiStreamJoinTitle(_ pcName: String) -> String {
        catalog.format("%@ is already streaming", pcName)
    }

    func multiStreamJoinSubtitle(_ active: Int, _ max: Int) -> String {
        catalog.format("%lld of %lld streams active on this PC.", active, max)
    }

    var multiStreamWatchTogether: String {
        catalog.text("Watch or play together")
    }

    func multiStreamWatchTogetherDetail(_ displayName: String) -> String {
        catalog.format("Join %@ with low-latency shared video.", displayName)
    }

    var multiStreamWatchTogetherGamepadNote: String {
        catalog.text("Your bound controller joins automatically as a player.")
    }

    var multiStreamOwnVirtualScreen: String {
        catalog.text("My own virtual screen")
    }

    var multiStreamOwnVirtualScreenDetail: String {
        catalog.text("Opens a dedicated virtual monitor sized for this Mac.")
    }

    var multiStreamWindowsFocusNote: String {
        catalog.text("Windows keeps keyboard and mouse focus on one screen at a time.")
    }

    var multiStreamTakeOverScreen: String {
        catalog.text("Take over screen")
    }

    // MARK: - Input policy badges & Admin roster

    var inputPolicyInteractive: String {
        catalog.text("Interactive")
    }

    var inputPolicyGamepadOnly: String {
        catalog.text("Gamepad only")
    }

    var inputPolicyViewOnly: String {
        catalog.text("View only")
    }

    func inputPolicyPlayerBadge(_ slot: Int) -> String {
        catalog.format("P%lld", slot)
    }

    func viewersCountAction(_ count: Int) -> String {
        catalog.format("Viewers (%lld)", count)
    }

    var rosterTitle: String {
        catalog.text("Active viewers")
    }

    var rosterEmpty: String {
        catalog.text("No other viewers connected.")
    }

    var rosterRemoveViewer: String {
        catalog.text("Remove viewer")
    }

    var rosterPauseGuestInput: String {
        catalog.text("Pause guest input")
    }

    var rosterResumeGuestInput: String {
        catalog.text("Resume guest input")
    }

    var rosterGuestInputPausedNote: String {
        catalog.text("Guest input is paused for non-admin viewers.")
    }

    var rosterAdminBadge: String {
        catalog.text("Admin")
    }

    // MARK: - Display switcher & PC detail streams

    var displaySwitcherLabel: String {
        catalog.text("Display")
    }

    var activeStreamsSection: String {
        catalog.text("Active streams")
    }

    // MARK: - D-99 Mode switch toast

    var playModeToastDesktop: String {
        catalog.text("Desktop mode")
    }

    var playModeToastGame: String {
        catalog.text("Game mode")
    }
}

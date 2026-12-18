// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// macOS 14–26 native integration strings: toolbar search, menu bar, Dock menu,
/// Launch at Login, interactive notifications, Edit menu, tooltips, and Shortcuts.
extension L10n {

    // MARK: - Search

    var searchPcsPrompt: String {
        catalog.text("Search PCs")
    }

    var noMatchingPcsTitle: String {
        catalog.text("No matching PCs")
    }

    var noMatchingPcsMessage: String {
        catalog.text("Try a different name or address.")
    }

    var searchEventsPrompt: String {
        catalog.text("Search events")
    }

    var noMatchingEventsMessage: String {
        catalog.text("No events match your search.")
    }

    var shortcutSearch: String {
        catalog.text("Search PCs or events")
    }

    // MARK: - Menu Bar & Dock

    var showInMenuBar: String {
        catalog.text("Show Dish in menu bar")
    }

    var showInMenuBarDetail: String {
        catalog.text("Keep a quick status icon in the macOS menu bar.")
    }

    var menuBarHiddenWhileBackgroundNote: String {
        catalog.text("Dish still runs in the background when the window closes. Click Dish in the Dock to open it again.")
    }

    var muteMicrophoneMenu: String {
        catalog.text("Mute Microphone")
    }

    var unmuteMicrophoneMenu: String {
        catalog.text("Unmute Microphone")
    }

    var showPcMenu: String {
        catalog.text("Show PC")
    }

    func reconnectPcMenu(_ name: String) -> String {
        catalog.format("Reconnect %@", name)
    }

    var menuBarStreamingLabel: String {
        catalog.text("Dish · Streaming")
    }

    var menuBarTroubleLabel: String {
        catalog.text("Dish · Connection issues")
    }

    // MARK: - Launch at Login

    var startDishAtLogin: String {
        catalog.text("Start Dish at login")
    }

    var startDishAtLoginDetail: String {
        catalog.text("Launch Dish automatically when you sign in to this Mac.")
    }

    var loginItemApprovalNeeded: String {
        catalog.text("macOS needs your approval in System Settings before Dish can start at login.")
    }

    var openLoginItems: String {
        catalog.text("Open Login Items")
    }

    // MARK: - System Notifications

    var showSettings: String {
        catalog.text("Show Settings")
    }

    func connectionTroubleTitle(_ pcName: String) -> String {
        catalog.format("%@ stopped responding", pcName)
    }

    var connectionTroubleBody: String {
        catalog.text("Dish is still running in the background. Reconnect or open Dish to check the link.")
    }

    func updateAvailableNotificationTitle(_ version: String) -> String {
        catalog.format("Dish %@ is available", version)
    }

    var updateAvailableNotificationBody: String {
        catalog.text("Open Settings to view the release details.")
    }

    // MARK: - Edit Menu & Copy

    var cutMenu: String {
        catalog.text("Cut")
    }

    var pasteMenu: String {
        catalog.text("Paste")
    }

    var deleteMenu: String {
        catalog.text("Delete")
    }

    var selectAllMenu: String {
        catalog.text("Select All")
    }

    var copyAddress: String {
        catalog.text("Copy address")
    }

    var addressCopied: String {
        catalog.text("Address copied")
    }

    func copiedToast(_ text: String) -> String {
        catalog.format("Copied %@", text)
    }

    // MARK: - Tooltips & Accessibility

    var liveSessionsTooltip: String {
        catalog.text("View and manage live sessions")
    }

    var controllerReportRateHelp: String {
        catalog.text("Controller report rate")
    }

    var motionReportRateHelp: String {
        catalog.text("Motion sensor report rate")
    }

    var customConnectionHelp: String {
        catalog.text("Connect to a Satellite or Moonlight host by address")
    }

    var scanAgainHelp: String {
        catalog.text("Scan your local network for PCs (⌘R)")
    }

    func shortcutTooltip(_ label: String, _ keys: String) -> String {
        catalog.format("%@ (%@)", label, keys)
    }

    // MARK: - App Intents Dialogs

    var intentStoppedStreaming: String {
        catalog.text("Stopped streaming on all connected PCs.")
    }

    var intentNothingStreaming: String {
        catalog.text("No streaming sessions are active right now.")
    }

    func intentConnectingPc(_ name: String) -> String {
        catalog.format("Connecting to %@.", name)
    }

    func intentPcNotFound(_ name: String) -> String {
        catalog.format("%@ is not available right now.", name)
    }

    var intentMicMuted: String {
        catalog.text("Controller microphones muted.")
    }

    var intentMicLive: String {
        catalog.text("Controller microphones unmuted.")
    }

    var intentNoMicArmed: String {
        catalog.text("No controller microphone is armed right now.")
    }

    func intentOpenedPlace(_ place: String) -> String {
        catalog.format("Opened %@ in Dish.", place)
    }

    // MARK: - Deep Link Notices

    var controllerNotFoundNotice: String {
        catalog.text("Controller not found.")
    }

    var pcNotFoundNotice: String {
        catalog.text("PC not found.")
    }
}

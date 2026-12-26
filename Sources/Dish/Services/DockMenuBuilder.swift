// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Foundation

/// Builds the native Dock icon context menu (`applicationDockMenu`) from the
/// pure `DockMenuState` mapper, keeping action handlers isolated on `@MainActor`.
@MainActor
final class DockMenuController: NSObject {
    struct Actions {
        let reconnectPc: @MainActor (String) -> Void
        let stopStreaming: @MainActor () -> Void
        let stopSoundAlone: @MainActor (String) -> Void
        let toggleMic: @MainActor () -> Void
        let showDish: @MainActor () -> Void
        let scanAgain: @MainActor () -> Void

        init(
            reconnectPc: @escaping @MainActor (String) -> Void,
            stopStreaming: @escaping @MainActor () -> Void,
            stopSoundAlone: @escaping @MainActor (String) -> Void = { _ in },
            toggleMic: @escaping @MainActor () -> Void,
            showDish: @escaping @MainActor () -> Void,
            scanAgain: @escaping @MainActor () -> Void
        ) {
            self.reconnectPc = reconnectPc
            self.stopStreaming = stopStreaming
            self.stopSoundAlone = stopSoundAlone
            self.toggleMic = toggleMic
            self.showDish = showDish
            self.scanAgain = scanAgain
        }
    }

    private var handlers: [Int: @MainActor () -> Void] = [:]

    func buildMenu(state: DockMenuState, actions: Actions) -> NSMenu {
        handlers.removeAll()
        let menu = NSMenu()
        menu.autoenablesItems = false
        addDisabledHeader(state.statusSummary, to: menu)
        addSessionItems(state, actions: actions, to: menu)
        if let soundStatus = state.soundAloneStatus,
           let stopSoundTitle = state.stopSoundTitle,
           let cid = state.soundAloneConnectionId
        {
            menu.addItem(.separator())
            addDisabledHeader(soundStatus, to: menu)
            addActionItem(stopSoundTitle, enabled: true, to: menu) {
                actions.stopSoundAlone(cid)
            }
        }
        if let micTitle = state.micToggleTitle {
            menu.addItem(.separator())
            addActionItem(micTitle, enabled: true, to: menu, handler: actions.toggleMic)
        }
        menu.addItem(.separator())
        addActionItem(state.showDishTitle, enabled: true, to: menu, handler: actions.showDish)
        addActionItem(state.scanAgainTitle, enabled: state.scanEnabled, to: menu, handler: actions.scanAgain)
        return menu
    }

    private func addSessionItems(_ state: DockMenuState, actions: Actions, to menu: NSMenu) {
        guard !state.troubledReconnects.isEmpty || state.stopStreamingTitle != nil else { return }
        menu.addItem(.separator())
        for item in state.troubledReconnects {
            let connectionId = item.id
            addActionItem(item.title, enabled: true, to: menu) {
                actions.reconnectPc(connectionId)
            }
        }
        if let stopTitle = state.stopStreamingTitle {
            addActionItem(stopTitle, enabled: true, to: menu, handler: actions.stopStreaming)
        }
    }

    private func addDisabledHeader(_ title: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func addActionItem(_ title: String, enabled: Bool, to menu: NSMenu, handler: @escaping @MainActor () -> Void) {
        let tag = handlers.count + 1
        handlers[tag] = handler
        let item = NSMenuItem(title: title, action: #selector(handleMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.tag = tag
        item.isEnabled = enabled
        menu.addItem(item)
    }

    @objc
    private func handleMenuItem(_ sender: NSMenuItem) {
        handlers[sender.tag]?()
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Dedicated `MenuBarExtra` label leaf observing only the narrow,
/// latency-stripped `model.liveHealth` slice so `DishApp.body` never
/// re-evaluates on 1 Hz RTT ticks (D-79, D-82).
struct MenuBarIconLabel: View {

    @Environment(AppModel.self) var model
    private let words = L10n.app

    var body: some View {
        let icon = menuBarIconState(health: model.liveHealth, words: words)
        Image(systemName: icon.symbolName)
            .accessibilityLabel(icon.accessibilityLabel)
    }
}

/// The compact session-scoped status menu behind the menu-bar item (D-50, D-69, D-72, D-79):
/// live status readout, per-session Reconnect / Disconnect / Show PC controls,
/// armed microphone toggle, Show Dish, Stop streaming (only while live),
/// Scan Again (when idle and Local Network is permitted), Diagnostics, and Quit
/// (confirming while live at `DishAppDelegate`).
/// Strictly preserves D-50: zero card-editing commands (Bind / Forget / Unbind).
struct MenuBarMenu: View {

    @Environment(AppModel.self) var model
    let show: (ExternalRequest) -> Void

    private let words = L10n.app

    private var state: MenuBarState {
        menuBarState(
            connections: model.connections,
            slots: model.slots,
            mic: model.micIndicator,
            isScanning: model.isScanningConnections,
            canScan: model.canScanLocalNetwork,
            soundAlone: model.menuBarSoundFacts,
            words: words
        )
    }

    var body: some View {
        let state = state
        Text(state.headline)
        if !state.sessions.isEmpty {
            Divider()
            ForEach(state.sessions) { session in
                Menu(session.label) {
                    if let reconnect = session.reconnectTitle {
                        Button(reconnect) { model.reconnect(session.id) }
                    }
                    Button(session.disconnectTitle) { model.disconnect(session.id) }
                    Button(session.showPcTitle) { show(.showPage(.pcDetail(connectionId: session.id))) }
                }
            }
        }
        if let soundStatus = state.soundAloneStatus,
           let stopSoundTitle = state.stopSoundTitle,
           let cid = state.soundAloneConnectionId
        {
            Divider()
            Text(soundStatus)
            Button(stopSoundTitle) { model.setScreenSoundOff(connectionId: cid) }
        }
        if let micTitle = state.micToggleTitle {
            Divider()
            Button(micTitle) { model.toggleAllMics() }
        }
        Divider()
        Button(words.showDish) { show(.showDestination(.home)) }
        if state.showsStopStreaming {
            Button(words.stopStreaming) { model.stopAllStreaming() }
        }
        if state.showsScanAgain {
            Button(words.scanAgainMenu) { _ = model.scanIfPermitted() }
                .disabled(!state.scanEnabled)
        }
        Button(words.diagnostics) { show(.showPage(.diagnostics)) }
        Divider()
        Button(words.quit) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

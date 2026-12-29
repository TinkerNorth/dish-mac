// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Dedicated `MenuBarExtra` label leaf observing only the narrow,
/// latency-stripped `playSession.overlay.liveHealth` slice (D-79, D-82).
struct MenuBarIconLabel: View {

    @Environment(PlaySessionStore.self) var playSession
    private let words = L10n.app

    var body: some View {
        let icon = menuBarIconState(health: playSession.overlay.liveHealth, words: words)
        Image(systemName: icon.symbolName)
            .accessibilityLabel(icon.accessibilityLabel)
    }
}

/// The compact session-scoped status menu behind the menu-bar item (D-50, D-69, D-72, D-79).
struct MenuBarMenu: View {

    @Environment(ConnectionsStore.self) var connections
    @Environment(ControllersStore.self) var controllers
    @Environment(PlaySessionStore.self) var playSession
    let show: (ExternalRequest) -> Void

    private let words = L10n.app

    private var state: MenuBarState {
        menuBarState(
            connections: connections.connections,
            slots: controllers.slots,
            mic: controllers.micIndicator,
            isScanning: connections.isScanning,
            canScan: connections.canScanLocalNetwork,
            soundAlone: playSession.menuBarSound,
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
                        Button(reconnect) { connections.reconnect(session.id) }
                    }
                    Button(session.disconnectTitle) { connections.disconnect(session.id) }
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
            Button(stopSoundTitle) { playSession.setSoundOff(connectionId: cid) }
        }
        if let micTitle = state.micToggleTitle {
            Divider()
            Button(micTitle) { controllers.toggleAllMics() }
        }
        Divider()
        Button(words.showDish) { show(.showDestination(.home)) }
        if state.showsStopStreaming {
            Button(words.stopStreaming) { connections.stopAllStreaming() }
        }
        if state.showsScanAgain {
            Button(words.scanAgainMenu) { _ = connections.scanIfPermitted() }
                .disabled(!state.scanEnabled)
        }
        Button(words.diagnostics) { show(.showPage(.diagnostics)) }
        Divider()
        Button(words.quit) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

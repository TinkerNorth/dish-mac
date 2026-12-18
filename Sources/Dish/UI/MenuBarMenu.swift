// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The compact session-scoped status menu behind the menu-bar item (D-50, D-69, D-72, D-79):
/// live status readout, per-session Reconnect / Disconnect / Show PC controls,
/// armed microphone toggle, Show Dish, Stop streaming (only while live),
/// Scan Again (when idle), Diagnostics, and Quit (confirming while live at `DishAppDelegate`).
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
            Button(words.scanAgainMenu) { model.scanAllConnections() }
                .disabled(!state.scanEnabled)
        }
        Button(words.diagnostics) { show(.showPage(.diagnostics)) }
        Divider()
        Button(words.quit) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

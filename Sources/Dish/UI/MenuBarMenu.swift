// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The compact status menu behind the menu-bar item (D-50, D-69, D-79):
/// live status readout, Show Dish, Stop streaming (only while live),
/// Diagnostics, and Quit (confirming while live at `DishAppDelegate`).
struct MenuBarMenu: View {

    @Environment(AppModel.self) var model
    let show: (ExternalRequest) -> Void

    private let words = L10n.app

    private var state: MenuBarState {
        menuBarState(connections: model.connections, slots: model.slots, words: words)
    }

    var body: some View {
        let state = state
        Text(state.headline)
        Divider()
        Button(words.showDish) { show(.showDestination(.home)) }
        if state.showsStopStreaming {
            Button(words.stopStreaming) { model.stopAllStreaming() }
        }
        Button(words.diagnostics) { show(.showPage(.diagnostics)) }
        Divider()
        Button(words.quit) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishTokens
import SwiftUI

/// Dedicated D-94 macOS Play window: zero-copy Metal `PictureSurfaceView` over
/// black `DishTheme.pictureGround`, floating auto-hiding `PlayPillView`, dark
/// chrome, and attached polite `Close <App>?` confirmation.
struct PlayWindowView: View {

    @Environment(AppModel.self) var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: PlayWindowController

    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @FocusState private var pillFocused: Bool

    private let words = L10n.app

    private var state: PlayWindowState {
        playWindowState(facts: model.playWindowFacts, isFullScreen: controller.isFullScreen, words: words)
    }

    private var closePresented: Binding<Bool> {
        Binding(
            get: { pendingClose != nil },
            set: { presented in
                if !presented {
                    pendingClose = nil
                    controller.isCloseDialogOpen = false
                }
            }
        )
    }

    var body: some View {
        let current = state
        ZStack(alignment: .top) {
            DishTheme.pictureGround.ignoresSafeArea()
            PictureSurfaceView(
                mailbox: model.playFrameMailbox,
                onDoubleClick: { controller.toggleFullScreen() }
            )
            .ignoresSafeArea()

            PlayPillView(
                state: current,
                onSoundHere: { bringSoundToPicture(current) },
                onToggleFullScreen: { controller.toggleFullScreen() },
                onCloseApp: { openCloseConfirm(current) },
                onStop: { stopPicture(current) },
                onHoverChange: { controller.setHoveringPill($0) }
            )
            .focused($pillFocused)
            .padding(.top, DishSize.playPillTopInset)
            .opacity(controller.pillVisible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: DishMotion.normal), value: controller.pillVisible)
            .allowsHitTesting(controller.pillVisible)
        }
        .background(
            PlayWindowHost(
                controller: controller,
                windowTitle: current.windowTitle,
                onUserClosed: { model.handlePlayWindowClosed() },
                onVisibilityChanged: { visible, miniaturized in
                    model.setPlayWindowVisibility(visible: visible, miniaturized: miniaturized)
                }
            )
        )
        .onAppear {
            controller.updateForceKeepVisible(current.keepPillVisible)
        }
        .onChange(of: current.keepPillVisible) { _, keep in
            controller.updateForceKeepVisible(keep)
        }
        .onChange(of: pillFocused) { _, focused in
            controller.setKeyboardFocused(focused)
        }
        .onChange(of: controller.requestCloseAppSheet) { _, requested in
            if requested {
                controller.requestCloseAppSheet = false
                openCloseConfirm(current)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingClose),
            isPresented: closePresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingClose, let cid = current.connectionId {
                Button(confirm.confirm, role: .destructive) {
                    pendingClose = nil
                    controller.isCloseDialogOpen = false
                    model.closeScreenApp(connectionId: cid, appId: confirm.appId, appName: confirm.appName)
                }
                Button(confirm.cancel, role: .cancel) {
                    pendingClose = nil
                    controller.isCloseDialogOpen = false
                }
            }
        } message: {
            if let confirm = pendingClose {
                Text(confirm.message)
            }
        }
    }

    /// `Sound Here` inside the Play pill while showing here sends `audio:"picture"` (`play-states.md`).
    private func bringSoundToPicture(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.setScreenSoundWithScreen(connectionId: cid)
    }

    private func openCloseConfirm(_ current: PlayWindowState) {
        guard let confirm = current.closeConfirm else { return }
        controller.isCloseDialogOpen = true
        pendingClose = confirm
    }

    private func stopPicture(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.stopScreen(connectionId: cid, alsoStopSoundHere: false)
    }
}

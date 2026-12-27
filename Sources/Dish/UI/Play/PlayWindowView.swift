// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishTokens
import SwiftUI

/// Dedicated D-96 video-player-style macOS Play window: zero-copy Metal
/// `PictureSurfaceView` over pure black `DishTheme.pictureGround`, ZERO chrome
/// at rest over clean live video, transient non-blocking status banner strictly
/// for abnormal/in-flight conditions, on-demand video-player command overlay,
/// opt-in non-interactive 2 Hz Telemetry HUD leaf, and two-stage Close / Force close.
struct PlayWindowView: View {

    @Environment(AppModel.self) var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: PlayWindowController

    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @State private var pendingForceClose: PcDetailCloseAppConfirmation?
    @FocusState private var overlayFocused: Bool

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

    private var forceClosePresented: Binding<Bool> {
        Binding(
            get: { pendingForceClose != nil },
            set: { presented in
                if !presented {
                    pendingForceClose = nil
                    controller.isForceCloseDialogOpen = false
                }
            }
        )
    }

    var body: some View {
        let current = state
        ZStack {
            DishTheme.pictureGround.ignoresSafeArea()
            PictureSurfaceView(
                mailbox: model.playFrameMailbox,
                onSingleClick: { controller.toggleOverlay() },
                onDoubleClick: { controller.toggleFullScreen() }
            )
            .ignoresSafeArea()

            PlayTelemetryHudLeaf(overlayVisible: controller.overlayVisible)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let banner = current.banner {
                PlayStatusBannerView(
                    banner: banner,
                    onForceClose: { openForceCloseConfirm(current) },
                    onDismiss: { dismissStillRunningBanner(current) }
                )
                .padding(.top, DishSize.playPillTopInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            if controller.overlayVisible {
                PlayCommandOverlayView(
                    state: current,
                    onResume: { controller.dismissOverlay() },
                    onLeaveStream: { leaveStream(current) },
                    onCloseApp: { openCloseConfirm(current) },
                    onForceClose: { openForceCloseConfirm(current) },
                    onSound: { handleSoundAction(current) },
                    onToggleFullScreen: { controller.toggleFullScreen() },
                    onHoverChange: { controller.setHoveringOverlay($0) }
                )
                .focused($overlayFocused)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: DishMotion.normal), value: controller.overlayVisible)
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
        .onChange(of: overlayFocused) { _, focused in
            controller.setKeyboardFocused(focused)
        }
        .onChange(of: controller.requestCloseAppSheet) { _, requested in
            if requested {
                controller.requestCloseAppSheet = false
                openCloseConfirm(current)
            }
        }
        .onChange(of: controller.requestForceCloseAppSheet) { _, requested in
            if requested {
                controller.requestForceCloseAppSheet = false
                openForceCloseConfirm(current)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingClose),
            isPresented: closePresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingClose, let cid = current.connectionId {
                Button(confirm.cancel, role: .cancel) {
                    pendingClose = nil
                    controller.isCloseDialogOpen = false
                }
                Button(confirm.confirm, role: .destructive) {
                    pendingClose = nil
                    controller.isCloseDialogOpen = false
                    model.closeScreenApp(connectionId: cid, appId: confirm.appId, appName: confirm.appName)
                }
            }
        } message: {
            if let confirm = pendingClose {
                Text(confirm.message)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingForceClose),
            isPresented: forceClosePresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingForceClose, let cid = current.connectionId {
                Button(confirm.cancel, role: .cancel) {
                    pendingForceClose = nil
                    controller.isForceCloseDialogOpen = false
                }
                Button(confirm.confirm, role: .destructive) {
                    pendingForceClose = nil
                    controller.isForceCloseDialogOpen = false
                    model.forceCloseScreenApp(connectionId: cid, appId: confirm.appId, appName: confirm.appName)
                }
            }
        } message: {
            if let confirm = pendingForceClose {
                Text(confirm.message)
            }
        }
    }

    private func handleSoundAction(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        switch current.soundAction.intent {
        case .mute:
            model.setScreenSoundOff(connectionId: cid)
        case .unmute, .soundWithScreen, .soundHere:
            model.setScreenSoundWithScreen(connectionId: cid)
        case .unsupported:
            break
        }
    }

    private func openCloseConfirm(_ current: PlayWindowState) {
        guard let confirm = current.closeConfirm else { return }
        controller.isCloseDialogOpen = true
        pendingClose = confirm
    }

    private func openForceCloseConfirm(_ current: PlayWindowState) {
        guard let confirm = current.forceCloseConfirm else { return }
        controller.isForceCloseDialogOpen = true
        pendingForceClose = confirm
    }

    private func dismissStillRunningBanner(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.dismissStillRunning(connectionId: cid)
    }

    private func leaveStream(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.stopScreen(connectionId: cid, alsoStopSoundHere: false)
    }
}

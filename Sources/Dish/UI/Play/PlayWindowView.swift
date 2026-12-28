// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Dedicated D-96/D-99/D-101 video-player-style macOS Play window: zero-copy Metal
/// `PictureSurfaceView` over pure black `DishTheme.pictureGround`, ZERO chrome
/// at rest over clean live video, Game Mode vs. Desktop Mode full input & FPS
/// pointer lock, wrapping on-demand Command Overlay, `Off | Compact | Full`
/// 2 Hz Telemetry HUD leaf, and two-stage Close / Force close.
struct PlayWindowView: View {

    @Environment(AppModel.self) var model
    @Environment(DishNotificationCenter.self) var notifications
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: PlayWindowController
    var onOpenAppLibrary: (String) -> Void = { _ in }

    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @State private var pendingForceClose: PcDetailCloseAppConfirmation?
    @FocusState private var overlayFocused: Bool

    private let words = L10n.app

    private var state: PlayWindowState {
        playWindowState(
            facts: model.playWindowFacts,
            isFullScreen: controller.isFullScreen,
            pointerLocked: model.playPointerLocked,
            words: words
        )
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
                sessionMode: current.sessionMode,
                pointerLocked: model.playPointerLocked,
                overlayVisible: controller.overlayVisible,
                onSingleClick: { controller.toggleOverlay() },
                onDoubleClick: { controller.toggleFullScreen() },
                onPointerAbs: { x, y in model.sendPlayPointerAbs(x: x, y: y) },
                onPointerRel: { dx, dy in model.sendPlayPointerRel(dx: dx, dy: dy) },
                onMouseButton: { btn, down in model.sendPlayMouseButton(button: btn, down: down) },
                onScroll: { vertical, horizontal in model.sendPlayScroll(vertical: vertical, horizontal: horizontal) },
                onTopEdgeSummon: { controller.summonOverlay() },
                onDisplayMetricsChanged: { model.updateDisplayMetrics($0) }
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
                    actions: overlayActions(current)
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
                sessionMode: current.sessionMode,
                pointerLocked: model.playPointerLocked,
                onUserClosed: { model.handlePlayWindowClosed() },
                onVisibilityChanged: { visible, miniaturized in
                    model.setPlayWindowVisibility(visible: visible, miniaturized: miniaturized)
                },
                onKey: { keyCode, down, mods, isRepeat in
                    model.sendPlayKey(macKeyCode: keyCode, down: down, modifiers: mods, isRepeat: isRepeat)
                },
                onReleaseKeys: { model.releasePlayKeys() },
                onPointerLockChanged: { locked in model.setPlayPointerLocked(locked) }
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

    private func overlayActions(_ current: PlayWindowState) -> PlayCommandOverlayActions {
        PlayCommandOverlayActions(
            onResume: { controller.dismissOverlay() },
            onLeaveStream: { leaveStream(current) },
            onCloseApp: { openCloseConfirm(current) },
            onForceClose: { openForceCloseConfirm(current) },
            onSound: { handleSoundAction(current) },
            onToggleFullScreen: { controller.toggleFullScreen() },
            onToggleInputMode: { model.togglePlaySessionMode() },
            onTogglePointerLock: { togglePointerLock(current) },
            onSendSpecialKey: { model.sendPlaySpecialKey($0) },
            onSendClipboard: sendLocalClipboard,
            onToggleClipboardSync: { enabled in
                if let cid = current.connectionId {
                    model.setClipboardSyncEnabled(enabled, for: cid)
                }
            },
            onChangeQuickSettings: { next in
                if let cid = current.connectionId {
                    model.applyLiveStreamSettings(next, for: cid)
                }
            },
            onResetQuickSettings: {
                if let cid = current.connectionId {
                    model.resetLiveStreamSettings(for: cid, appId: current.appId)
                }
            },
            onSaveForGame: { saveLiveForGame(current) },
            onSaveForPc: { saveLiveForPc(current) },
            onSwitchApp: { item in handleSwitchApp(item, current: current) },
            onLowerBitrate: { lowerBitrate(current) },
            onHoverChange: { controller.setHoveringOverlay($0) },
            onAudioPopoverOpenChange: { open in
                controller.setMenuOpen(open)
                model.setAudioStreamPopoverOpen(open)
            },
            audioStreamActions: audioStreamActions(current)
        )
    }

    private func audioStreamActions(_ current: PlayWindowState) -> PlayAudioStreamActions {
        PlayAudioStreamActions(
            onSelectRoute: { choice in
                guard let cid = current.connectionId else { return }
                switch choice {
                case .withScreen: model.setScreenSoundWithScreen(connectionId: cid)
                case .off: model.setScreenSoundOff(connectionId: cid)
                }
            },
            onSelectLocalMute: { choice in
                model.setScreenSoundLocalMuted(choice == .mutedLocally)
            },
            onChangeQuickSettings: { next in
                if let cid = current.connectionId {
                    model.applyLiveStreamSettings(next, for: cid)
                }
            },
            onResetAudioDefaults: {
                guard let cid = current.connectionId else { return }
                var next = current.quickSettings.settings
                next.soundFormat = .auto
                next.soundStrategy = .auto
                model.applyLiveStreamSettings(next, for: cid)
            },
            onSaveForGame: { saveLiveForGame(current) },
            onSaveForPc: { saveLiveForPc(current) }
        )
    }

    private func togglePointerLock(_ current: PlayWindowState) {
        let locked = model.togglePlayPointerLock()
        if locked, current.sessionMode == .game {
            controller.dismissOverlay()
        }
    }

    private func sendLocalClipboard() {
        if let text = PlayClipboardBridge.readSafeLocalText() {
            model.sendPlayClipboardText(text)
        }
    }

    private func handleSwitchApp(_ item: PlaySwitchAppItem, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        if item.isAllApps {
            controller.dismissOverlay()
            onOpenAppLibrary(cid)
        } else {
            controller.dismissOverlay()
            model.playApp(connectionId: cid, appId: item.id)
        }
    }

    private func lowerBitrate(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        var next = current.quickSettings.settings
        next.maxBitrateKbps = 15000
        model.applyLiveStreamSettings(next, for: cid)
    }

    private func saveLiveForGame(_ current: PlayWindowState) {
        guard let cid = current.connectionId, let appId = current.appId else { return }
        model.saveLiveSettingsForGame(connectionId: cid, appId: appId, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForGameToast, key: "play.saveGameSettings")
    }

    private func saveLiveForPc(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.saveLiveSettingsForPc(connectionId: cid, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForPcToast, key: "play.savePcSettings")
    }

    private func handleSoundAction(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        if current.isMoonlight {
            let shouldMute = current.soundAction.intent == .mute
            model.setScreenSoundMutedForMoonlight(shouldMute, connectionId: cid)
            return
        }
        switch current.soundAction.intent {
        case .audioStream, .unsupported:
            break
        case .mute:
            model.setScreenSoundOff(connectionId: cid)
        case .unmute, .soundWithScreen, .soundHere:
            model.setScreenSoundWithScreen(connectionId: cid)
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

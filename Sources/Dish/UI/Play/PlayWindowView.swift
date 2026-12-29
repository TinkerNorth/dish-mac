// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Dedicated D-96/D-99/D-101/D-106/D-109 video-player-style macOS Play window:
/// zero-copy Metal `PictureSurfaceView` over pure black `DishTheme.pictureGround`,
/// ZERO chrome at rest over clean live video, Game Mode vs. Desktop Mode full input
/// & FPS pointer lock, wrapping on-demand Command Overlay with universal popover
/// auto-hide holds (MAC-P0-3), `Off | Compact | Full` 2 Hz Telemetry HUD leaf,
/// single-fix D-102 diagnostics, and two-stage Close / Force close.
struct PlayWindowView: View {

    @Environment(AppModel.self) var model
    @Environment(DishNotificationCenter.self) var notifications
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: PlayWindowController
    var onOpenAppLibrary: (String) -> Void = { _ in }
    var onShowConnectionCheck: (String) -> Void = { _ in }

    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @State private var pendingForceClose: PcDetailCloseAppConfirmation?
    @State private var cursorInsideSurface = false
    @FocusState private var overlayFocused: Bool

    private let words = L10n.app

    private var state: PlayWindowState {
        playWindowState(
            facts: model.playWindowFacts,
            isFullScreen: controller.isFullScreen,
            pointerLocked: model.playPointerLocked,
            snapshots: model.screenSnapshots,
            modeToast: model.playModeToastMode,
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
                onCursorInsideChanged: { cursorInsideSurface = $0 },
                onDisplayMetricsChanged: { model.updateDisplayMetrics($0) }
            )
            .ignoresSafeArea()

            PlayTelemetryHudLeaf(
                overlayVisible: controller.overlayVisible,
                topSafeInset: controller.topSafeAreaInset
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            topBanners(current)

            if let toastLabel = current.modeToastLabel {
                PlayModeToastView(label: toastLabel, symbolName: current.modeToastSymbolName)
                    .padding(.bottom, DishSize.playPillTopInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
            }

            if controller.overlayVisible {
                PlayCommandOverlayView(
                    state: current,
                    controller: controller,
                    actions: overlayActions(current),
                    topSafeInset: controller.topSafeAreaInset
                )
                .focused($overlayFocused)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: DishMotion.normal), value: controller.overlayVisible)
        .background(playWindowHost(current))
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
}

private extension PlayWindowView {
    func topBanners(_ current: PlayWindowState) -> some View {
        VStack(spacing: DishSpace.s2) {
            if let banner = current.banner {
                PlayStatusBannerView(
                    banner: banner,
                    onForceClose: { openForceCloseConfirm(current) },
                    onDismiss: { dismissStillRunningBanner(current) }
                )
            }
            if let hint = current.diagnosticHint {
                PlayDiagnosticBannerView(
                    hint: hint,
                    dismissHelp: current.dismissHelp,
                    onAction: { handleDiagnosticAction($0, current: current) },
                    onDismiss: { model.dismissPlayDiagnostic() }
                )
            }
            if let conflict = current.conflictBanner {
                PlayConflictBannerView(
                    banner: conflict,
                    onJoinLive: {
                        if let cid = current.connectionId, let displayId = conflict.fallbackDisplayId {
                            model.joinMultiStreamAttach(connectionId: cid, displayId: displayId, appId: nil)
                        }
                    },
                    onDismiss: { model.dismissMultiStreamConflict() }
                )
            }
        }
        .padding(.top, DishSize.playPillTopInset + controller.topSafeAreaInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func playWindowHost(_ current: PlayWindowState) -> some View {
        PlayWindowHost(
            controller: controller,
            mailbox: model.playFrameMailbox,
            windowTitle: current.windowTitle,
            sessionMode: current.sessionMode,
            pointerLocked: model.playPointerLocked,
            swapCommandControl: current.swapCommandControl,
            cursorInsideSurface: cursorInsideSurface,
            onUserClosed: { model.handlePlayWindowClosed() },
            onVisibilityChanged: { visible, miniaturized in
                model.setPlayWindowVisibility(visible: visible, miniaturized: miniaturized)
            },
            onOcclusionChanged: { occluded in
                model.setPlayWindowOcclusion(occluded)
            },
            onKey: { keyCode, down, mods, isRepeat in
                model.sendPlayKey(macKeyCode: keyCode, down: down, modifiers: mods, isRepeat: isRepeat)
            },
            onReleaseKeys: { model.releasePlayKeys() },
            onPointerLockChanged: { locked in model.setPlayPointerLocked(locked) }
        )
    }

    func overlayActions(_ current: PlayWindowState) -> PlayCommandOverlayActions {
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
            onSendVirtualKey: { model.sendPlayVirtualKey(hidUsage: $0, modifiers: $1) },
            onSendClipboard: sendLocalClipboard,
            onToggleClipboardSync: { toggleClipboardSync($0, current: current) },
            onChangeQuickSettings: { applyLiveSettings($0, current: current) },
            onResetQuickSettings: { resetLiveSettings(current) },
            onSaveForGame: { saveLiveForGame(current) },
            onSaveForPc: { saveLiveForPc(current) },
            onSwitchApp: { handleSwitchApp($0, current: current) },
            onSwitchDisplay: { switchDisplay($0, current: current) },
            onSelectDestination: { handleSelectDestination($0, current: current) },
            onRefreshDestinations: { refreshDestinations(current) },
            onSetViewerInputPolicy: { setViewerPolicy(streamId: $0, mode: $1, current: current) },
            onRemoveViewer: { removeViewer(streamId: $0, current: current) },
            onTogglePanicMute: { togglePanicMute($0, current: current) },
            onHoverChange: { controller.setHoveringOverlay($0) },
            onPopoverOpenChange: { handlePopoverOpenChange($0, open: $1, current: current) },
            audioStreamActions: audioStreamActions(current)
        )
    }

    func toggleClipboardSync(_ enabled: Bool, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.setClipboardSyncEnabled(enabled, for: cid)
    }

    func applyLiveSettings(_ settings: StreamQuickSettings, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.applyLiveStreamSettings(settings, for: cid)
    }

    func resetLiveSettings(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.resetLiveVideoSettings(for: cid, appId: current.appId)
    }

    func switchDisplay(_ displayId: String, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.switchPlayDisplay(connectionId: cid, displayId: displayId)
    }

    func refreshDestinations(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.setScreenTargetsPolling(true, for: cid)
    }

    func setViewerPolicy(streamId: UInt32, mode: StreamInputControlMode, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.setViewerInputPolicy(connectionId: cid, streamId: streamId, mode: mode)
    }

    func removeViewer(streamId: UInt32, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.removeViewerStream(connectionId: cid, streamId: streamId)
    }

    func togglePanicMute(_ muted: Bool, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.setRosterPanicMute(connectionId: cid, muted: muted)
    }

    func handlePopoverOpenChange(
        _ kind: PlayOverlayPopoverKind,
        open: Bool,
        current: PlayWindowState
    ) {
        if kind == .audioStream {
            model.setAudioStreamPopoverOpen(open)
        } else if kind == .destination, let cid = current.connectionId {
            model.setScreenTargetsPolling(open, for: cid)
        } else if kind == .roster, open, let cid = current.connectionId {
            model.refreshMultiStreamRoster(connectionId: cid)
        }
    }

    func audioStreamActions(_ current: PlayWindowState) -> PlayAudioStreamActions {
        let cid = current.connectionId
        return PlayAudioStreamActions(
            onSelectRoute: { choice in
                guard let cid else { return }
                model.setScreenAudioRouteV8(choice.multiStreamRoute, for: cid)
            },
            onReclaimSoundHere: {
                if let cid {
                    model.setScreenSoundWithScreen(connectionId: cid)
                }
            },
            onSelectLocalMute: { model.setScreenSoundLocalMuted($0 == .mutedLocally) },
            onChangeQuickSettings: {
                if let cid {
                    model.applyLiveStreamSettings($0, for: cid)
                }
            },
            onResetAudioDefaults: { resetAudioDefaults(current) },
            onSaveForGame: { saveLiveAudioForGame(current) },
            onSaveForPc: { saveLiveAudioForPc(current) }
        )
    }

    func resetAudioDefaults(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.resetLiveAudioSettings(for: cid, appId: current.appId)
    }

    func handleDiagnosticAction(_ action: StreamDiagnosticAction, current: PlayWindowState) {
        switch action {
        case let .lowerBitrate(kbps):
            guard let cid = current.connectionId else { return }
            var next = current.quickSettings.settings
            next.maxBitrateKbps = kbps
            model.applyLiveStreamSettings(next, for: cid)
            model.dismissPlayDiagnostic()
        case .switchToH264:
            model.switchPlayToH264()
        case .checkConnection, .howToFix:
            if let cid = current.connectionId {
                onShowConnectionCheck(cid)
            }
        }
    }

    func handleSelectDestination(_ targetId: String?, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        if let targetId, !targetId.isEmpty {
            controller.dismissOverlay()
            model.selectPlayDestination(targetId, for: cid)
        } else {
            model.selectPlayDestination(nil, for: cid)
        }
    }

    func togglePointerLock(_ current: PlayWindowState) {
        let locked = model.togglePlayPointerLock()
        if locked, current.sessionMode == .game {
            controller.dismissOverlay()
        }
    }

    func sendLocalClipboard() {
        if let text = PlayClipboardBridge.readSafeLocalText() {
            model.sendPlayClipboardText(text)
        }
    }

    func handleSwitchApp(_ item: PlaySwitchAppItem, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        if item.isAllApps {
            controller.dismissOverlay()
            onOpenAppLibrary(cid)
        } else {
            controller.dismissOverlay()
            model.playApp(connectionId: cid, appId: item.id)
        }
    }

    func saveLiveForGame(_ current: PlayWindowState) {
        guard let cid = current.connectionId, let appId = current.appId else { return }
        model.saveLiveVideoSettingsForGame(connectionId: cid, appId: appId, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForGameToast, key: "play.saveGameSettings")
    }

    func saveLiveForPc(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.saveLiveVideoSettingsForPc(connectionId: cid, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForPcToast, key: "play.savePcSettings")
    }

    func saveLiveAudioForGame(_ current: PlayWindowState) {
        guard let cid = current.connectionId, let appId = current.appId else { return }
        model.saveLiveAudioSettingsForGame(connectionId: cid, appId: appId, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForGameToast, key: "play.saveGameAudioSettings")
    }

    func saveLiveAudioForPc(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.saveLiveAudioSettingsForPc(connectionId: cid, settings: current.quickSettings.settings)
        notifications.info(title: current.savedForPcToast, key: "play.savePcAudioSettings")
    }

    func handleSoundAction(_ current: PlayWindowState) {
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

    func openCloseConfirm(_ current: PlayWindowState) {
        guard let confirm = current.closeConfirm else { return }
        controller.isCloseDialogOpen = true
        pendingClose = confirm
    }

    func openForceCloseConfirm(_ current: PlayWindowState) {
        guard let confirm = current.forceCloseConfirm else { return }
        controller.isForceCloseDialogOpen = true
        pendingForceClose = confirm
    }

    func dismissStillRunningBanner(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.dismissStillRunning(connectionId: cid)
    }

    func leaveStream(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        model.leavePlayStream(connectionId: cid, keepSoundAlone: false)
    }
}

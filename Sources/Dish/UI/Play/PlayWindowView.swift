// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Dedicated D-96/D-99/D-101/D-106/D-109 video-player-style macOS Play window.
struct PlayWindowView: View {

    @Environment(PlaySessionStore.self) var playSession
    @Environment(ConnectionsStore.self) var connections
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
            facts: playSession.window,
            isFullScreen: controller.isFullScreen,
            pointerLocked: playSession.overlay.pointerLocked,
            snapshots: playSession.snapshots,
            modeToast: playSession.overlay.modeToastMode,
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
                mailbox: playSession.frameMailbox,
                sessionMode: current.sessionMode,
                pointerLocked: playSession.overlay.pointerLocked,
                overlayVisible: controller.overlayVisible,
                onSingleClick: { controller.toggleOverlay() },
                onDoubleClick: { controller.toggleFullScreen() },
                onPointerAbs: { playSession.sendInput(.pointerAbs(x: $0, y: $1)) },
                onPointerRel: { playSession.sendInput(.pointerRel(dx: $0, dy: $1)) },
                onMouseButton: { playSession.sendInput(.mouseButton(button: $0, down: $1)) },
                onScroll: { playSession.sendInput(.scroll(vertical: $0, horizontal: $1)) },
                onTopEdgeSummon: { controller.summonOverlay() },
                onCursorInsideChanged: { cursorInsideSurface = $0 },
                onDisplayMetricsChanged: { playSession.performPlay(.updateDisplayMetrics($0)) }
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
                    playSession.performPlay(.closeApp(connectionId: cid, appId: confirm.appId, appName: confirm.appName))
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
                    playSession.performPlay(.forceCloseApp(connectionId: cid, appId: confirm.appId, appName: confirm.appName))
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
                    onDismiss: { playSession.performPlay(.dismissDiagnostic) }
                )
            }
            if let conflict = current.conflictBanner {
                PlayConflictBannerView(
                    banner: conflict,
                    onJoinLive: {
                        if let cid = current.connectionId, let displayId = conflict.fallbackDisplayId {
                            playSession.performMultiStream(.joinAttach(connectionId: cid, displayId: displayId, appId: nil))
                        }
                    },
                    onDismiss: { playSession.performMultiStream(.dismissConflict) }
                )
            }
        }
        .padding(.top, DishSize.playPillTopInset + controller.topSafeAreaInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func playWindowHost(_ current: PlayWindowState) -> some View {
        PlayWindowHost(
            controller: controller,
            mailbox: playSession.frameMailbox,
            windowTitle: current.windowTitle,
            sessionMode: current.sessionMode,
            pointerLocked: playSession.overlay.pointerLocked,
            swapCommandControl: current.swapCommandControl,
            cursorInsideSurface: cursorInsideSurface,
            onUserClosed: { playSession.performPlay(.windowClosed) },
            onVisibilityChanged: { visible, miniaturized in
                playSession.performPlay(.setWindowVisibility(visible: visible, miniaturized: miniaturized))
            },
            onOcclusionChanged: { playSession.performPlay(.setWindowOcclusion($0)) },
            onKey: { keyCode, down, mods, isRepeat in
                playSession.sendInput(.key(macKeyCode: keyCode, down: down, modifiers: mods, isRepeat: isRepeat))
            },
            onReleaseKeys: { playSession.sendInput(.releaseKeys) },
            onPointerLockChanged: { playSession.sendInput(.setPointerLocked($0)) }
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
            onToggleInputMode: { playSession.performPlay(.toggleSessionMode) },
            onTogglePointerLock: { togglePointerLock(current) },
            onSendSpecialKey: { playSession.sendInput(.specialKey($0)) },
            onSendVirtualKey: { playSession.sendInput(.virtualKey(hidUsage: $0, modifiers: $1)) },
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
        connections.perform(.setClipboardSync(enabled, connectionId: cid))
    }

    func applyLiveSettings(_ settings: StreamQuickSettings, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performSettings(.applyLive(settings, connectionId: cid))
    }

    func resetLiveSettings(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performSettings(.resetLiveVideo(connectionId: cid, appId: current.appId))
    }

    func switchDisplay(_ displayId: String, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performMultiStream(.switchDisplay(connectionId: cid, displayId: displayId))
    }

    func refreshDestinations(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performPlay(.setTargetsPolling(connectionId: cid))
    }

    func setViewerPolicy(streamId: UInt32, mode: StreamInputControlMode, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performMultiStream(.setViewerInputPolicy(connectionId: cid, streamId: streamId, mode: mode))
    }

    func removeViewer(streamId: UInt32, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performMultiStream(.removeViewerStream(connectionId: cid, streamId: streamId))
    }

    func togglePanicMute(_ muted: Bool, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performMultiStream(.setRosterPanicMute(connectionId: cid, muted: muted))
    }

    func handlePopoverOpenChange(
        _ kind: PlayOverlayPopoverKind,
        open: Bool,
        current: PlayWindowState
    ) {
        if kind == .audioStream {
            playSession.performPlay(.setAudioPopoverOpen(open))
        } else if kind == .destination, let cid = current.connectionId {
            playSession.performPlay(.setTargetsPolling(connectionId: open ? cid : nil))
        } else if kind == .roster, open, let cid = current.connectionId {
            playSession.performMultiStream(.refreshRoster(connectionId: cid))
        }
    }

    func audioStreamActions(_ current: PlayWindowState) -> PlayAudioStreamActions {
        let cid = current.connectionId
        return PlayAudioStreamActions(
            onSelectRoute: { choice in
                guard let cid else { return }
                playSession.performMultiStream(.setAudioRouteV8(choice.multiStreamRoute, connectionId: cid))
            },
            onReclaimSoundHere: {
                if let cid {
                    playSession.performPlay(.setSoundWithScreen(connectionId: cid))
                }
            },
            onSelectLocalMute: { playSession.performPlay(.setLocalMuted($0 == .mutedLocally)) },
            onChangeQuickSettings: {
                if let cid {
                    playSession.performSettings(.applyLive($0, connectionId: cid))
                }
            },
            onResetAudioDefaults: { resetAudioDefaults(current) },
            onSaveForGame: { saveLiveAudioForGame(current) },
            onSaveForPc: { saveLiveAudioForPc(current) }
        )
    }

    func resetAudioDefaults(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performSettings(.resetLiveAudio(connectionId: cid, appId: current.appId))
    }

    func handleDiagnosticAction(_ action: StreamDiagnosticAction, current: PlayWindowState) {
        switch action {
        case let .lowerBitrate(kbps):
            guard let cid = current.connectionId else { return }
            var next = current.quickSettings.settings
            next.maxBitrateKbps = kbps
            playSession.performSettings(.applyLive(next, connectionId: cid))
            playSession.performPlay(.dismissDiagnostic)
        case .switchToH264:
            playSession.performPlay(.switchToH264)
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
            playSession.performPlay(.selectDestination(targetId: targetId, connectionId: cid))
        } else {
            playSession.performPlay(.selectDestination(targetId: nil, connectionId: cid))
        }
    }

    func togglePointerLock(_ current: PlayWindowState) {
        let locked = playSession.togglePointerLock()
        if locked, current.sessionMode == .game {
            controller.dismissOverlay()
        }
    }

    func sendLocalClipboard() {
        if let text = PlayClipboardBridge.readSafeLocalText() {
            playSession.sendInput(.clipboardText(text))
        }
    }

    func handleSwitchApp(_ item: PlaySwitchAppItem, current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        controller.dismissOverlay()
        if item.isAllApps {
            onOpenAppLibrary(cid)
        } else {
            playSession.performPlay(.playApp(connectionId: cid, appId: item.id))
        }
    }

    func saveLiveForGame(_ current: PlayWindowState) {
        guard let cid = current.connectionId, let appId = current.appId else { return }
        playSession.performSettings(.saveLiveVideoForGame(connectionId: cid, appId: appId, settings: current.quickSettings.settings))
        notifications.info(title: current.savedForGameToast, key: "play.saveGameSettings")
    }

    func saveLiveForPc(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performSettings(.saveLiveVideoForPc(connectionId: cid, settings: current.quickSettings.settings))
        notifications.info(title: current.savedForPcToast, key: "play.savePcSettings")
    }

    func saveLiveAudioForGame(_ current: PlayWindowState) {
        guard let cid = current.connectionId, let appId = current.appId else { return }
        playSession.performSettings(.saveLiveAudioForGame(connectionId: cid, appId: appId, settings: current.quickSettings.settings))
        notifications.info(title: current.savedForGameToast, key: "play.saveGameAudioSettings")
    }

    func saveLiveAudioForPc(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performSettings(.saveLiveAudioForPc(connectionId: cid, settings: current.quickSettings.settings))
        notifications.info(title: current.savedForPcToast, key: "play.savePcAudioSettings")
    }

    func handleSoundAction(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        if current.isMoonlight {
            let shouldMute = current.soundAction.intent == .mute
            playSession.performPlay(.setMoonlightMuted(shouldMute, connectionId: cid))
            return
        }
        switch current.soundAction.intent {
        case .audioStream, .unsupported:
            break
        case .mute:
            playSession.performPlay(.setSoundOff(connectionId: cid))
        case .unmute, .soundWithScreen, .soundHere:
            playSession.performPlay(.setSoundWithScreen(connectionId: cid))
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
        playSession.performPlay(.dismissStillRunning(connectionId: cid))
    }

    func leaveStream(_ current: PlayWindowState) {
        guard let cid = current.connectionId else { return }
        playSession.performMultiStream(.leave(connectionId: cid, keepSoundAlone: false))
    }
}

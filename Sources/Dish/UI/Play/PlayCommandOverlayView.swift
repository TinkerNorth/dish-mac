// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Transient non-blocking top-center status banner shown strictly for abnormal
/// or in-flight stream conditions (D-96). Never rendered at rest over clean video.
struct PlayStatusBannerView: View {

    let banner: PlayStatusBannerVisual
    let onForceClose: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            statusMark(banner.mark)
            Text(banner.text)
                .dishFont(.detail)
                .foregroundColor(banner.tone)
                .lineLimit(1)
            if let forceLabel = banner.forceCloseLabel {
                Button(forceLabel, role: .destructive, action: onForceClose)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }
            if let dismissHelp = banner.dismissHelp {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .padding(DishSpace.s1)
                }
                .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                .help(dismissHelp)
                .accessibilityLabel(dismissHelp)
            }
        }
        .padding(.horizontal, DishSpace.s6)
        .frame(height: DishSize.playPillHeight)
        .background(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
        )
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
    }

    @ViewBuilder
    private func statusMark(_ mark: PlayStatusMarkVisual) -> some View {
        switch mark {
        case let .dot(color):
            Circle()
                .fill(color)
                .frame(width: DishSize.statusDot, height: DishSize.statusDot)
        case let .ring(color):
            Circle()
                .strokeBorder(color, lineWidth: DishSize.selectedStroke)
                .frame(width: DishSize.statusDot, height: DishSize.statusDot)
        case .spinner:
            DishSpinner(size: DishSize.buttonSpinner)
        case let .triangle(color):
            Image(systemName: "exclamationmark.triangle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
        case let .cross(color):
            Image(systemName: "xmark.circle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
        }
    }
}

/// Callbacks for the D-96/D-99/D-101 on-demand Command Overlay.
struct PlayCommandOverlayActions {
    let onResume: () -> Void
    let onLeaveStream: () -> Void
    let onCloseApp: () -> Void
    let onForceClose: () -> Void
    let onSound: () -> Void
    let onToggleFullScreen: () -> Void
    let onToggleInputMode: () -> Void
    let onTogglePointerLock: () -> Void
    let onSendSpecialKey: (SpecialKeyChord) -> Void
    let onSendClipboard: () -> Void
    let onToggleClipboardSync: (Bool) -> Void
    let onChangeQuickSettings: (StreamQuickSettings) -> Void
    let onResetQuickSettings: () -> Void
    let onSaveForGame: () -> Void
    let onSaveForPc: () -> Void
    let onSwitchApp: (PlaySwitchAppItem) -> Void
    let onLowerBitrate: () -> Void
    let onHoverChange: (Bool) -> Void
    let onAudioPopoverOpenChange: (Bool) -> Void
    let audioStreamActions: PlayAudioStreamActions
}

/// D-96/D-99/D-101 on-demand Video-Player Command Overlay:
/// - Soft top and bottom gradient scrims
/// - Top bar with `<App> · <PC>`, D-96 muted/elsewhere sound badge, and dismiss button
/// - Responsive wrapping `FlowLayout` bottom command bar safe at `480 px` & `+40%` `en-XA`
/// - `Force close` substitutes in place for `Close app`
/// - `Input: Game / Desktop`, `Special keys`, opt-in `Clipboard`, `Quality`, `Switch app` strip
struct PlayCommandOverlayView: View {

    let state: PlayWindowState
    let actions: PlayCommandOverlayActions

    @State private var specialKeysOpen = false
    @State private var clipboardOpen = false
    @State private var qualityOpen = false
    @State private var audioStreamOpen = false

    var body: some View {
        ZStack {
            scrimLayer
            VStack(spacing: DishSpace.s3) {
                topBar
                Spacer(minLength: 0)
                if let hint = state.congestionHint, let actionTitle = state.lowerBitrateTitle {
                    congestionStrip(hint: hint, actionTitle: actionTitle)
                }
                if !state.switchApps.isEmpty {
                    switchAppStrip
                }
                bottomCommandBar
            }
            .padding(DishSize.playPillTopInset)
        }
    }

    private var scrimLayer: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [DishTheme.playOverlayScrim, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: DishSize.playOverlayScrimHeight)
            Spacer(minLength: 0)
            LinearGradient(
                colors: [.clear, DishTheme.playOverlayScrim],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: DishSize.playOverlayScrimHeight)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.overlayTitle)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(1)
            if let badge = state.topBarSoundBadge {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: badge.symbolName)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                    Text(badge.text)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, DishSpace.s3)
                .padding(.vertical, DishSpace.s1)
                .background(
                    RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                        .fill(DishTheme.surfaceFloating)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                        .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
                )
            }
            Spacer(minLength: 0)
            Button(action: actions.onResume) {
                Image(systemName: "xmark")
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
                    .frame(width: DishSize.target, height: DishSize.target)
            }
            .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
            .help(state.dismissHelp)
            .accessibilityLabel(state.dismissHelp)
        }
        .onHover(perform: actions.onHoverChange)
    }

    private func congestionStrip(hint: String, actionTitle: String) -> some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: state.congestionSymbolName)
                .dishFont(.caption)
                .foregroundColor(DishTheme.warning)
            Text(hint)
                .dishFont(.caption)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(2)
            Button(actionTitle, action: actions.onLowerBitrate)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .controlSize(.small)
        }
        .padding(.horizontal, DishSpace.s5)
        .padding(.vertical, DishSpace.s2)
        .background(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .strokeBorder(DishTheme.warning, lineWidth: DishSize.hairline)
        )
        .onHover(perform: actions.onHoverChange)
    }

    private var switchAppStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                ForEach(state.switchApps) { item in
                    Button {
                        actions.onSwitchApp(item)
                    } label: {
                        HStack(spacing: DishSpace.s2) {
                            Image(systemName: item.symbolName)
                                .dishFont(.caption)
                            Text(item.name)
                                .dishFont(.caption)
                                .lineLimit(1)
                            if item.isRunning {
                                StatusDot(color: DishTheme.success)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(item.tint)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: DishSize.contentMaxReading)
        .onHover(perform: actions.onHoverChange)
    }

    private var bottomCommandBar: some View {
        FlowLayout(spacing: DishSpace.s3) {
            resumeButton
            leaveStreamButton
            closeOrForceCloseButton
            inputModeButton
            if state.showsPointerLockAction {
                pointerLockButton
            }
            specialKeysButton
            clipboardButton
            qualityButton
            PlayTelemetryToggleLeaf()
            soundButton
            fullScreenButton
        }
        .padding(.horizontal, DishSpace.s5)
        .padding(.vertical, DishSpace.s3)
        .background(
            RoundedRectangle(cornerRadius: DishSize.floatingRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.floatingRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
        )
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
        .onHover(perform: actions.onHoverChange)
    }

    private var resumeButton: some View {
        Button(action: actions.onResume) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "play.fill")
                    .dishFont(.detail)
                Text(state.resumeTitle)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onPrimary)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(DishTheme.primary)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    private var leaveStreamButton: some View {
        Button(action: actions.onLeaveStream) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .dishFont(.detail)
                Text(state.leaveStreamTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .help(state.leaveStreamHelp)
    }

    @ViewBuilder
    private var closeOrForceCloseButton: some View {
        if state.canForceClose {
            Button(state.forceCloseTitle, role: .destructive, action: actions.onForceClose)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        } else if state.canCloseApp {
            Button(state.closeAppTitle, role: .destructive, action: actions.onCloseApp)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
    }

    private var inputModeButton: some View {
        Button(action: actions.onToggleInputMode) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.inputModeSymbolName)
                    .dishFont(.detail)
                Text(state.inputModeLabel)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    private var pointerLockButton: some View {
        Button(action: actions.onTogglePointerLock) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "cursorarrow.click.2")
                    .dishFont(.detail)
                Text(state.pointerLockTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    private var specialKeysButton: some View {
        Button {
            specialKeysOpen.toggle()
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "keyboard")
                    .dishFont(.detail)
                Text(state.specialKeysTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: $specialKeysOpen, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                specialKeyRow(state.winCmdTitle, chord: .metaKey)
                specialKeyRow(state.altTabTitle, chord: .altTab)
                specialKeyRow(state.ctrlAltDelTitle, chord: .ctrlAltDel)
                specialKeyRow(state.escTitle, chord: .escape)
            }
            .padding(DishSpace.s4)
        }
    }

    private func specialKeyRow(_ title: String, chord: SpecialKeyChord) -> some View {
        Button(title) {
            specialKeysOpen = false
            actions.onSendSpecialKey(chord)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    private var clipboardButton: some View {
        Button {
            clipboardOpen.toggle()
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "doc.on.clipboard")
                    .dishFont(.detail)
                Text(state.clipboardTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: $clipboardOpen, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Button(state.sendClipboardTitle) {
                    clipboardOpen = false
                    actions.onSendClipboard()
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                Toggle(
                    state.clipboardSyncLabel,
                    isOn: Binding(
                        get: { state.clipboardSyncEnabled },
                        set: { actions.onToggleClipboardSync($0) }
                    )
                )
            }
            .padding(DishSpace.s5)
            .frame(minWidth: DishSize.railExpanded)
        }
    }
}

private extension PlayCommandOverlayView {
    var qualityButton: some View {
        Button {
            qualityOpen.toggle()
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "slider.horizontal.3")
                    .dishFont(.detail)
                Text(state.quickSettingsTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: $qualityOpen, arrowEdge: .top) {
            StreamQuickSettingsForm(
                visual: state.quickSettings,
                onChange: actions.onChangeQuickSettings,
                onReset: actions.onResetQuickSettings,
                onSaveForGame: actions.onSaveForGame,
                onSaveForPc: actions.onSaveForPc
            )
            .padding(DishSpace.s5)
            .frame(minWidth: DishSize.overlayWidth)
        }
    }

    var soundButton: some View {
        Button {
            if state.soundAction.intent == .audioStream {
                audioStreamOpen.toggle()
            } else {
                actions.onSound()
            }
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.soundAction.symbolName)
                    .dishFont(.detail)
                Text(state.soundAction.title)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .disabled(!state.soundAction.isEnabled)
        .accessibilityHint(state.soundAction.accessibilityHint)
        .popover(isPresented: $audioStreamOpen, arrowEdge: .top) {
            PlayAudioStreamPopover(visual: state.audioStream, actions: actions.audioStreamActions)
        }
        .onChange(of: audioStreamOpen) { _, open in actions.onAudioPopoverOpenChange(open) }
        .onDisappear { actions.onAudioPopoverOpenChange(false) }
    }

    var fullScreenButton: some View {
        Button(action: actions.onToggleFullScreen) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.fullScreenSymbolName)
                    .dishFont(.detail)
                Text(state.fullScreenTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }
}

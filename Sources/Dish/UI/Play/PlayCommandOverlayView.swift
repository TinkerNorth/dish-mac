// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Callbacks for the D-96/D-99/D-101/D-106/D-109 on-demand Command Overlay.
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
    let onSendVirtualKey: (UInt16, HidModifierMask) -> Void
    let onSendClipboard: () -> Void
    let onToggleClipboardSync: (Bool) -> Void
    let onChangeQuickSettings: (StreamQuickSettings) -> Void
    let onResetQuickSettings: () -> Void
    let onSaveForGame: () -> Void
    let onSaveForPc: () -> Void
    let onSwitchApp: (PlaySwitchAppItem) -> Void
    let onSwitchDisplay: (String) -> Void
    let onSelectDestination: (String?) -> Void
    let onRefreshDestinations: () -> Void
    let onSetViewerInputPolicy: (UInt32, StreamInputControlMode) -> Void
    let onRemoveViewer: (UInt32) -> Void
    let onTogglePanicMute: (Bool) -> Void
    let onHoverChange: (Bool) -> Void
    let onPopoverOpenChange: (PlayOverlayPopoverKind, Bool) -> Void
    let audioStreamActions: PlayAudioStreamActions
}

/// D-96/D-99/D-101/D-106/D-109 on-demand Video-Player Command Overlay:
/// - Soft top and bottom gradient scrims
/// - Top bar with `<App> · <PC>`, D-96 muted/elsewhere sound badge, Protocol 8
///   input policy badge, display switcher, and dismiss button
/// - Single `activePopover: PlayOverlayPopoverKind?` protecting ALL 7 popovers
///   against the 4 s auto-hide timer (MAC-P0-3)
/// - Responsive wrapping `FlowLayout` bottom command bar safe at `480 px` & `+40%` `en-XA`
struct PlayCommandOverlayView: View {

    let state: PlayWindowState
    let actions: PlayCommandOverlayActions
    var topSafeInset: CGFloat = 0
    var toggleVirtualKeyboardTick = 0

    @State var activePopover: PlayOverlayPopoverKind?

    var body: some View {
        ZStack {
            scrimLayer
            VStack(spacing: DishSpace.s3) {
                topBar
                if let infoBanner = state.multiStreamInfoBanner {
                    multiStreamInfoStrip(infoBanner)
                }
                Spacer(minLength: 0)
                if !state.switchApps.isEmpty {
                    switchAppStrip
                }
                bottomCommandBar
            }
            .padding(.top, DishSize.playPillTopInset + topSafeInset)
            .padding(.horizontal, DishSize.playPillTopInset)
            .padding(.bottom, DishSize.playPillTopInset)
        }
        .onChange(of: activePopover) { previous, next in
            if let previous, previous != next {
                actions.onPopoverOpenChange(previous, false)
            }
            if let next {
                actions.onPopoverOpenChange(next, true)
            }
        }
        .onChange(of: toggleVirtualKeyboardTick) { _, _ in
            togglePopover(.virtualKeyboard)
        }
        .onDisappear {
            if let current = activePopover {
                activePopover = nil
                actions.onPopoverOpenChange(current, false)
            }
        }
    }

    func popoverBinding(_ kind: PlayOverlayPopoverKind) -> Binding<Bool> {
        Binding(
            get: { activePopover == kind },
            set: { presented in
                if presented {
                    activePopover = kind
                } else if activePopover == kind {
                    activePopover = nil
                }
            }
        )
    }

    func togglePopover(_ kind: PlayOverlayPopoverKind) {
        if activePopover == kind {
            activePopover = nil
        } else {
            activePopover = kind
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
        HStack(spacing: DishSpace.s3) {
            Text(state.overlayTitle)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(1)
            if let badge = state.topBarSoundBadge {
                topBarPill(text: badge.text, symbolName: badge.symbolName, tone: DishTheme.muted)
            }
            if let policy = state.inputPolicyBadge {
                topBarPill(text: policy.text, symbolName: policy.symbolName, tone: policy.tone)
            }
            if !state.displayItems.isEmpty {
                displaySwitcherMenu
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

    private func topBarPill(text: String, symbolName: String, tone: Color) -> some View {
        HStack(spacing: DishSpace.s2) {
            Image(systemName: symbolName)
                .dishFont(.caption)
                .foregroundColor(tone)
            Text(text)
                .dishFont(.caption)
                .foregroundColor(tone)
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

    private var displaySwitcherMenu: some View {
        Menu {
            ForEach(state.displayItems) { item in
                Button {
                    actions.onSwitchDisplay(item.id)
                } label: {
                    HStack {
                        Text(item.label)
                        if item.isActive {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: DishSpace.s1) {
                Image(systemName: "display")
                    .dishFont(.caption)
                Text(state.displaySwitcherLabel)
                    .dishFont(.caption)
            }
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
    }

    private func multiStreamInfoStrip(_ text: String) -> some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(DishTheme.onSurface)
            .padding(.horizontal, DishSpace.s4)
            .padding(.vertical, DishSpace.s2)
            .background(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .fill(DishTheme.surfaceFloating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
            )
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
            virtualKeyboardButton
            clipboardButton
            qualityButton
            if let moveTitle = state.moveScreenTitle {
                moveScreenButton(moveTitle)
            }
            if let viewersTitle = state.viewersActionTitle {
                viewersButton(viewersTitle)
            }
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
}

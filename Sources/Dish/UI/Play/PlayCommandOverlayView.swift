// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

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

/// D-96 on-demand Video-Player Command Overlay: soft top and bottom edge
/// gradient scrims, `<App> · <PC>` title bar with dismiss control, and a
/// floating dark bottom bar with peer controls (`Resume`, `Leave stream`,
/// `Close app`, `Force close`, `Telemetry`, `Sound`, `Full screen`).
struct PlayCommandOverlayView: View {

    let state: PlayWindowState
    let onResume: () -> Void
    let onLeaveStream: () -> Void
    let onCloseApp: () -> Void
    let onForceClose: () -> Void
    let onSound: () -> Void
    let onToggleFullScreen: () -> Void
    let onHoverChange: (Bool) -> Void

    var body: some View {
        ZStack {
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

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomCommandBar
            }
            .padding(DishSize.playPillTopInset)
        }
    }

    private var topBar: some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.overlayTitle)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onResume) {
                Image(systemName: "xmark")
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
                    .frame(width: DishSize.target, height: DishSize.target)
            }
            .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
            .help(state.dismissHelp)
            .accessibilityLabel(state.dismissHelp)
        }
        .onHover(perform: onHoverChange)
    }

    private var bottomCommandBar: some View {
        HStack(spacing: DishSpace.s3) {
            Button(action: onResume) {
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

            Button(action: onLeaveStream) {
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

            if state.canCloseApp {
                Button(state.closeAppTitle, role: .destructive, action: onCloseApp)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }

            if state.canForceClose {
                Button(state.forceCloseTitle, role: .destructive, action: onForceClose)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }

            PlayTelemetryToggleLeaf()

            Button(action: onSound) {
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

            Button(action: onToggleFullScreen) {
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
        .onHover(perform: onHoverChange)
    }
}

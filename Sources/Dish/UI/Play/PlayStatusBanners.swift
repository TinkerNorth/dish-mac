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
                        .foregroundColor(DishTheme.playPillMuted)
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
                .fill(DishTheme.playPillSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.hairline)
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

/// Actionable D-102 single-fix Play diagnostic banner (`UDP blocked`, `Monitor off`,
/// sustained `Congestion`, and fatal decoder `Switch to H.264`).
struct PlayDiagnosticBannerView: View {

    let hint: StreamDiagnosticHint
    let dismissHelp: String
    let onAction: (StreamDiagnosticAction) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .dishFont(.caption)
                .foregroundColor(DishTheme.warning)
            Text(hint.message)
                .dishFont(.caption)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(2)
            Button(hint.actionTitle) {
                onAction(hint.action)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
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
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
    }
}

/// Transient 1.5 s non-interactive D-99 mode-switch toast (`Desktop mode` / `Game mode`).
struct PlayModeToastView: View {

    let label: String
    let symbolName: String

    var body: some View {
        HStack(spacing: DishSpace.s2) {
            Image(systemName: symbolName)
                .dishFont(.detail)
                .foregroundColor(DishTheme.primary)
            Text(label)
                .dishFont(.detail)
                .foregroundColor(DishTheme.playPillText)
        }
        .padding(.horizontal, DishSpace.s5)
        .frame(height: DishSize.playPillHeight)
        .background(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .fill(DishTheme.playPillSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.hairline)
        )
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
        .allowsHitTesting(false)
    }
}

/// Explicit Protocol 8 multi-stream 409/503 conflict banner (`MS-MAC-04`: never silent auto-attach).
struct PlayConflictBannerView: View {

    let banner: PlayConflictBannerVisual
    let onJoinLive: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .dishFont(.caption)
                .foregroundColor(DishTheme.warning)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(banner.title)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
                Text(banner.message)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            if let joinTitle = banner.joinLiveTitle {
                Button(joinTitle, action: onJoinLive)
                    .buttonStyle(.borderedProminent)
                    .tint(DishTheme.primary)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .padding(DishSpace.s1)
            }
            .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
            .help(banner.dismissHelp)
            .accessibilityLabel(banner.dismissHelp)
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
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
    }
}

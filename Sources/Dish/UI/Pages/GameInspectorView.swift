// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Non-sheet 340 px trailing Game Detail & Per-Game Settings Inspector (D-103, D-104).
/// Mounted via macOS 14+ `.inspector(isPresented:)` — never `.sheet(`.
struct GameInspectorView: View {
    let state: GameInspectorState
    let onPlay: () -> Void
    let onRequestCloseApp: (PcDetailCloseAppConfirmation) -> Void
    var onRequestForceCloseApp: (PcDetailCloseAppConfirmation) -> Void = { _ in }
    let onChangeSettings: (StreamSettingsOverride) -> Void
    let onResetSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s6) {
                heroHeader
                actionBar
                if !state.metadataRows.isEmpty {
                    metadataSection
                }
                settingsSection
            }
            .padding(DishSpace.s6)
        }
        .background(DishTheme.background)
        .onExitCommand(perform: onDismiss)
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            DishFramedArtworkView(
                request: state.heroRequest,
                appId: state.id,
                monogram: state.monogram,
                symbolName: state.symbolName,
                isLandscapeContainer: true
            )
            .frame(maxWidth: .infinity)
            .frame(height: DishSize.heroBannerHeight)
            .clipped()

            LinearGradient(
                colors: [.clear, DishTheme.artScrim],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: DishSpace.s2) {
                HStack(alignment: .top) {
                    badgeRow
                    Spacer(minLength: 0)
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.artOnScrim)
                            .frame(width: DishSize.target, height: DishSize.target)
                    }
                    .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                    .help(state.closeInspectorHelp)
                    .accessibilityLabel(state.closeInspectorHelp)
                }
                Spacer(minLength: 0)
                if let logoRequest = state.logoRequest {
                    AppArtworkImageView(request: logoRequest, contentMode: .fit) {
                        heroTitleBlock
                    }
                    .frame(maxWidth: DishSize.launcherTileWidth, maxHeight: DishSize.cardTileLarge, alignment: .leading)
                } else {
                    heroTitleBlock
                }
            }
            .padding(DishSpace.s4)
        }
        .frame(height: DishSize.heroBannerHeight)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private var heroTitleBlock: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.name)
                .dishFont(.title3)
                .foregroundColor(DishTheme.artOnScrim)
                .lineLimit(2)
            if let subtitle = state.subtitle {
                Text(subtitle)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.artOnScrim)
                    .lineLimit(1)
            }
        }
    }

    private var badgeRow: some View {
        HStack(spacing: DishSpace.s2) {
            ForEach(state.badges) { badge in
                LibraryCornerBadgePill(badge: badge)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: DishSpace.s3) {
            Button(action: onPlay) {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "play.fill")
                        .dishFont(.detail)
                    Text(state.playTitle)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

            if let forceConfirm = state.forceCloseConfirm {
                Button(state.forceCloseTitle, role: .destructive) {
                    onRequestForceCloseApp(forceConfirm)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            } else if let confirm = state.closeConfirm {
                Button(state.closeAppTitle, role: .destructive) {
                    onRequestCloseApp(confirm)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            ForEach(state.metadataRows) { row in
                HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
                    Text(row.label)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                    Spacer(minLength: DishSpace.s2)
                    Text(row.value)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.onSurface)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(DishSpace.s5)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s3) {
                Text(state.streamSettings.sectionTitle)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                StreamInheritanceBadge(
                    text: state.streamSettings.badgeText,
                    tone: state.streamSettings.badgeTone,
                    fill: state.streamSettings.badgeFill
                )
            }
            StreamSettingsOverrideForm(
                visual: state.streamSettings,
                onChange: onChangeSettings,
                onReset: onResetSettings
            )
        }
        .padding(DishSpace.s5)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

/// Compact corner badge pill shared by Library poster cards and the Game Inspector (D-104).
struct LibraryCornerBadgePill: View {
    let badge: AppLibraryCornerBadge

    var body: some View {
        HStack(spacing: DishSpace.s1) {
            if badge.showsGreenDot {
                StatusDot(color: DishTheme.success)
            }
            Text(badge.text)
                .dishFont(.caption)
                .foregroundColor(badge.foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, DishSpace.s2)
        .padding(.vertical, DishSpace.s1)
        .background(
            RoundedRectangle(cornerRadius: DishSize.posterBadgeRadius, style: .continuous)
                .fill(badge.fill)
        )
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Pinned 16:9 launcher tile (`Desktop`, `Steam Big Picture`, `Playnite`, D-104).
struct AppLibraryLauncherCardView: View {
    let tile: AppLibraryTileState
    var isCurrent = false
    let onPlay: () -> Void
    let onInspect: () -> Void

    @State private var hovered = false

    private var showsHoverControls: Bool {
        if hovered {
            return true
        }
        return isCurrent
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                ZStack(alignment: .bottomLeading) {
                    DishFramedArtworkView(
                        request: tile.coverRequest,
                        appId: tile.id,
                        monogram: tile.monogram,
                        symbolName: tile.symbolName,
                        isLandscapeContainer: true
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: DishSize.launcherTileHeight)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, DishTheme.artScrim],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    HStack(spacing: DishSpace.s2) {
                        Text(tile.name)
                            .dishFont(.heading)
                            .foregroundColor(DishTheme.artOnScrim)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if tile.isRunning {
                            StatusDot(color: DishTheme.success)
                        }
                    }
                    .padding(DishSpace.s4)
                }
                .frame(maxWidth: .infinity)
                .frame(height: DishSize.launcherTileHeight)
                .background(DishTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                        .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
                )
            }
            .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.cardRadius))
            .accessibilityLabel(tile.accessibilityLabel)

            if showsHoverControls {
                Button(action: onInspect) {
                    Image(systemName: "gearshape")
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.artOnScrim)
                        .frame(width: DishSize.target, height: DishSize.target)
                        .background(
                            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                                .fill(DishTheme.artScrim)
                        )
                }
                .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                .help(tile.settingsHelp)
                .accessibilityLabel(tile.settingsHelp)
                .padding(DishSpace.s3)
            }
        }
        .onHover { hovered = $0 }
    }
}

/// Adaptive 2:3 portrait game poster card with hover Play pill, 32x32 gear button,
/// max 2 corner badges, and deterministic monogram + glyph fallback (D-104).
struct AppLibraryPosterCardView: View {
    let tile: AppLibraryTileState
    let isCurrent: Bool
    let onPlay: () -> Void
    let onInspect: () -> Void

    @State private var hovered = false

    private var showsHoverControls: Bool {
        if hovered {
            return true
        }
        return isCurrent
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                posterSurface
            }
            .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.cardRadius))
            .accessibilityLabel(tile.accessibilityLabel)

            if showsHoverControls {
                Button(action: onInspect) {
                    Image(systemName: "gearshape")
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.artOnScrim)
                        .frame(width: DishSize.target, height: DishSize.target)
                        .background(
                            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                                .fill(DishTheme.artScrim)
                        )
                }
                .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                .help(tile.settingsHelp)
                .accessibilityLabel(tile.settingsHelp)
                .padding(DishSpace.s3)
            }
        }
        .onHover { hovered = $0 }
    }

    private var posterSurface: some View {
        ZStack {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    DishFramedArtworkView(
                        request: tile.coverRequest,
                        appId: tile.id,
                        monogram: tile.monogram,
                        symbolName: tile.symbolName,
                        isLandscapeContainer: false
                    )
                }
                .clipped()

            LinearGradient(
                colors: [.clear, DishTheme.artScrim],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: DishSpace.s2) {
                HStack(spacing: DishSpace.s1) {
                    ForEach(tile.badges) { badge in
                        LibraryCornerBadgePill(badge: badge)
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                if hovered {
                    HStack(spacing: DishSpace.s2) {
                        Image(systemName: "play.fill")
                            .dishFont(.caption)
                        Text(tile.playLabel)
                            .dishFont(.caption)
                    }
                    .foregroundColor(DishTheme.onPrimary)
                    .padding(.horizontal, DishSpace.s4)
                    .padding(.vertical, DishSpace.s2)
                    .background(
                        RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                            .fill(DishTheme.primary)
                    )
                }
                Text(tile.name)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.artOnScrim)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(DishSpace.s4)
        }
        .background(DishTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

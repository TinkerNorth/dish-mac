// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Visual inputs for a single app tile on a 340 pt Mac Play card (`A1`–`A34`, D-91, D-104).
struct PlayAppTileVisual: Equatable, Identifiable {
    let id: String
    let name: String
    let symbolName: String
    let isRunning: Bool
    let isSelected: Bool
    let isDisabled: Bool
    let isAllApps: Bool
    let accessibilityLabel: String
    let hasArt: Bool
    let artEtag: String?

    init(
        id: String,
        name: String,
        symbolName: String,
        isRunning: Bool,
        isSelected: Bool,
        isDisabled: Bool,
        isAllApps: Bool,
        accessibilityLabel: String,
        hasArt: Bool = false,
        artEtag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.isRunning = isRunning
        self.isSelected = isSelected
        self.isDisabled = isDisabled
        self.isAllApps = isAllApps
        self.accessibilityLabel = accessibilityLabel
        self.hasArt = hasArt
        self.artEtag = artEtag
    }
}

/// Visual state of the Play card status mark (`status-mark.md`).
enum PlayStatusMarkVisual: Equatable {
    case dot(Color)
    case ring(Color)
    case spinner
    case triangle(Color)
    case cross(Color)
}

/// Visual state of the `Sound here` icon button at the end of a Play card status band.
struct PlaySoundButtonVisual: Equatable {
    let symbolName: String
    let isActive: Bool
    let isEnabled: Bool
    let tooltip: String
}

/// Visual state of the `Stop` icon button at the end of a Play card status band.
struct PlayStopButtonVisual: Equatable {
    let isEnabled: Bool
    let tooltip: String
}

/// Visual inputs for a 340 pt Mac Play card (`A1`–`A34`, mac.md, D-91, D-94).
struct PlayCardVisual: Equatable {
    let pcName: String
    let address: String
    let statusText: String
    let statusTone: Color
    let statusMark: PlayStatusMarkVisual
    let pcFix: PcTileVisual.ActionVisual?
    let soundButton: PlaySoundButtonVisual?
    let stopButton: PlayStopButtonVisual?
    let tiles: [PlayAppTileVisual]
    let accessibilitySummary: String
}

/// 340 pt deterministic Mac Play card (174 pt Default / 190 pt Large, mac.md, D-91, D-94, D-104).
struct HomePlayCard<TileArtwork: View, HeaderAccessory: View>: View {

    let visual: PlayCardVisual
    let buttonsFocusable: Bool
    let onOpenPc: () -> Void
    let onSelectTile: (PlayAppTileVisual) -> Void
    let onToggleSoundHere: () -> Void
    let onStop: () -> Void
    let onPcFix: () -> Void
    let tileArtwork: (PlayAppTileVisual) -> TileArtwork
    @ViewBuilder let headerAccessory: () -> HeaderAccessory

    @Environment(\.dishTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.playCardHeightLarge : DishSize.playCardHeightDefault
    }

    private var tileSize: CGFloat {
        isLarge ? DishSize.cardTileLarge : DishSize.cardTileDefault
    }

    private var tileGlyph: CGFloat {
        isLarge ? DishSize.cardTileGlyphLarge : DishSize.glyphMd
    }

    private var appTileHeight: CGFloat {
        isLarge ? DishSize.playAppTileHeightLarge : DishSize.playAppTileHeightDefault
    }

    private var targetHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.target
    }

    private var dotSize: CGFloat {
        isLarge ? DishSize.cardDotLarge : DishSize.statusDot
    }

    private var markSize: CGFloat {
        isLarge ? DishSize.cardStatusMarkLarge : DishSize.cardStatusMarkDefault
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer(minLength: DishSpace.s4)
                statusLine
                Spacer(minLength: DishSpace.s2)
                appRow
            }
            .padding(DishSpace.cardInset)
        }
        .frame(width: DishSize.desktopCardWidth, alignment: .topLeading)
        .background {
            Button(action: onOpenPc) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(DishCardButtonStyle())
            .focusable(false)
            .accessibilityLabel(visual.accessibilitySummary)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DishSpace.s5) {
            ZStack {
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .fill(DishTheme.surfaceDim)
                BrandIcon(kind: .satellite, state: .default, size: tileGlyph)
            }
            .frame(width: tileSize, height: tileSize)

            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(visual.pcName)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                    .help(visual.pcName)
                if !visual.address.isEmpty {
                    Text(visual.address)
                        .dishFont(.monoDetail, tabular: true)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(visual.address)
                }
            }
            Spacer(minLength: DishSpace.s2)
            headerAccessory()
        }
    }

    private var statusLine: some View {
        HStack(spacing: DishSpace.s3) {
            statusMarkView
            Text(visual.statusText)
                .dishFont(.body)
                .foregroundColor(visual.statusTone)
                .lineLimit(1)
                .help(visual.statusText)
            Spacer(minLength: DishSpace.s2)
            trailingControls
        }
        .frame(minHeight: targetHeight)
    }

    @ViewBuilder
    private var statusMarkView: some View {
        switch visual.statusMark {
        case let .dot(color):
            Circle()
                .fill(color)
                .frame(width: dotSize, height: dotSize)
        case let .ring(color):
            Circle()
                .strokeBorder(color, lineWidth: DishSize.selectedStroke)
                .frame(width: dotSize, height: dotSize)
        case .spinner:
            DishSpinner(size: DishSize.buttonSpinner)
        case let .triangle(color):
            Image(systemName: "exclamationmark.triangle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
                .frame(width: markSize, height: markSize)
        case let .cross(color):
            Image(systemName: "xmark.circle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
                .frame(width: markSize, height: markSize)
        }
    }

    @ViewBuilder
    private var trailingControls: some View {
        if let fix = visual.pcFix {
            pcFixButton(fix)
        } else {
            HStack(spacing: DishSpace.s2) {
                if let sound = visual.soundButton {
                    soundIconButton(sound)
                }
                if let stop = visual.stopButton {
                    stopIconButton(stop)
                }
            }
        }
    }

    @ViewBuilder
    private func pcFixButton(_ action: PcTileVisual.ActionVisual) -> some View {
        if action.prominent {
            Button(action: onPcFix) {
                Text(action.title)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onPrimary)
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            .controlSize(isLarge ? .large : .regular)
            .frame(minHeight: targetHeight)
            .contentShape(Rectangle())
            .focusable(buttonsFocusable)
        } else {
            Button(action: onPcFix) {
                Text(action.title)
                    .dishFont(.body)
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            .controlSize(isLarge ? .large : .regular)
            .frame(minHeight: targetHeight)
            .contentShape(Rectangle())
            .focusable(buttonsFocusable)
        }
    }

    private func soundIconButton(_ sound: PlaySoundButtonVisual) -> some View {
        Button(action: onToggleSoundHere) {
            Image(systemName: sound.symbolName)
                .dishFont(.body)
                .foregroundColor(sound.isActive ? DishTheme.onPrimaryFill : DishTheme.onSurface)
                .frame(width: targetHeight, height: targetHeight)
                .background(
                    RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                        .fill(sound.isActive ? DishTheme.primaryFill : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                        .strokeBorder(
                            sound.isActive ? DishTheme.primary : Color.clear,
                            lineWidth: DishSize.playSoundActiveBorder
                        )
                )
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.tileRadius))
        .disabled(!sound.isEnabled)
        .help(sound.tooltip)
        .accessibilityLabel(sound.tooltip)
        .accessibilityAddTraits(sound.isActive ? .isSelected : [])
        .focusable(buttonsFocusable)
    }

    private func stopIconButton(_ stop: PlayStopButtonVisual) -> some View {
        Button(action: onStop) {
            Image(systemName: "stop.fill")
                .dishFont(.body)
                .foregroundColor(DishTheme.onSurface)
                .frame(width: targetHeight, height: targetHeight)
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.tileRadius))
        .disabled(!stop.isEnabled)
        .help(stop.tooltip)
        .accessibilityLabel(stop.tooltip)
        .focusable(buttonsFocusable)
    }

    private var appRow: some View {
        HStack(spacing: DishSpace.s3) {
            ForEach(0 ..< 3, id: \.self) { index in
                if index < visual.tiles.count {
                    appTileButton(visual.tiles[index])
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: appTileHeight)
                }
            }
        }
    }

    private func appTileButton(_ tile: PlayAppTileVisual) -> some View {
        Button {
            onSelectTile(tile)
        } label: {
            appTileContent(tile)
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.tileRadius))
        .disabled(tile.isDisabled)
        .help(tile.name)
        .accessibilityLabel(tile.accessibilityLabel)
        .accessibilityAddTraits(tile.isSelected ? .isSelected : [])
        .focusable(buttonsFocusable)
    }

    private func appTileContent(_ tile: PlayAppTileVisual) -> some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: DishSpace.s2) {
                Image(systemName: tile.symbolName)
                    .dishFont(.tileGlyph)
                    .foregroundColor(tileForeground(tile))
                Text(tile.name)
                    .dishFont(.caption)
                    .foregroundColor(tileForeground(tile))
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, DishSpace.s2)
            .padding(.vertical, DishSpace.s3)
            .frame(maxWidth: .infinity)
            .frame(height: appTileHeight)

            tileArtwork(tile)
                .frame(maxWidth: .infinity)
                .frame(height: appTileHeight)

            if tile.isSelected {
                RoundedRectangle(cornerRadius: DishSize.playBarRadius, style: .continuous)
                    .fill(DishTheme.primary)
                    .frame(width: DishSize.playSelectedBarWidth, height: DishSize.playSelectedBarHeight)
                    .padding(.bottom, DishSize.playSelectedBarInset)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if tile.isRunning {
                Circle()
                    .fill(DishTheme.success)
                    .frame(width: DishSize.statusDot, height: DishSize.statusDot)
                    .padding(DishSpace.s3)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .fill(tile.isSelected ? DishTheme.primaryFill : DishTheme.surfaceDim)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .strokeBorder(tileContrastStroke(tile), lineWidth: DishSize.hairline)
        )
    }
}

private extension HomePlayCard {
    func tileForeground(_ tile: PlayAppTileVisual) -> Color {
        if tile.isDisabled {
            return DishTheme.muted
        }
        return tile.isSelected ? DishTheme.onPrimaryFill : DishTheme.onSurface
    }

    func tileContrastStroke(_ tile: PlayAppTileVisual) -> Color {
        guard contrast == .increased else { return Color.clear }
        return tile.isDisabled ? DishTheme.disabled : DishTheme.outlineStrong
    }
}

extension HomePlayCard where TileArtwork == EmptyView, HeaderAccessory == EmptyView {
    init(
        visual: PlayCardVisual,
        buttonsFocusable: Bool,
        onOpenPc: @escaping () -> Void,
        onSelectTile: @escaping (PlayAppTileVisual) -> Void,
        onToggleSoundHere: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onPcFix: @escaping () -> Void
    ) {
        self.init(
            visual: visual,
            buttonsFocusable: buttonsFocusable,
            onOpenPc: onOpenPc,
            onSelectTile: onSelectTile,
            onToggleSoundHere: onToggleSoundHere,
            onStop: onStop,
            onPcFix: onPcFix,
            tileArtwork: { _ in EmptyView() },
            headerAccessory: { EmptyView() }
        )
    }
}

extension HomePlayCard where HeaderAccessory == EmptyView {
    init(
        visual: PlayCardVisual,
        buttonsFocusable: Bool,
        onOpenPc: @escaping () -> Void,
        onSelectTile: @escaping (PlayAppTileVisual) -> Void,
        onToggleSoundHere: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onPcFix: @escaping () -> Void,
        tileArtwork: @escaping (PlayAppTileVisual) -> TileArtwork
    ) {
        self.init(
            visual: visual,
            buttonsFocusable: buttonsFocusable,
            onOpenPc: onOpenPc,
            onSelectTile: onSelectTile,
            onToggleSoundHere: onToggleSoundHere,
            onStop: onStop,
            onPcFix: onPcFix,
            tileArtwork: tileArtwork,
            headerAccessory: { EmptyView() }
        )
    }
}

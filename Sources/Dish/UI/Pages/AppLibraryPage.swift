// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishEngine
import DishTokens
import SwiftUI

/// Pushed full-page App Library grid with cached box art & deterministic glyph fallback (zero `.sheet(`).
struct AppLibraryPage: View {

    @Environment(AppModel.self) private var model
    let connectionId: String

    @State private var searchQuery = ""
    private let words = L10n.app

    private var state: AppLibraryPageState {
        appLibraryPageState(
            connectionId: connectionId,
            connections: model.connections,
            libraryAppsByPc: model.playLibraryApps,
            snapshots: model.screenSnapshots,
            moonlightAppsByPc: model.connectionsFacts.moonlight.apps,
            searchQuery: searchQuery,
            words: words
        )
    }

    var body: some View {
        AppLibraryPageContent(
            connectionId: connectionId,
            state: state,
            searchQuery: $searchQuery,
            artCache: model.playAppArt,
            onPlay: { model.playApp(connectionId: connectionId, appId: $0) },
            onLoadArt: { model.loadAppArt(connectionId: connectionId, appId: $0) }
        )
        .onAppear {
            model.loadAppLibrary(connectionId: connectionId)
        }
    }
}

private struct AppLibraryPageContent: View {
    let connectionId: String
    let state: AppLibraryPageState
    @Binding var searchQuery: String
    let artCache: [String: Data]
    let onPlay: (String) -> Void
    let onLoadArt: (String) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: DishSize.railExpanded, maximum: DishSize.desktopCardWidth), spacing: DishSpace.cardGap)
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                if let empty = state.emptyTitle {
                    EmptyStateCard(title: empty, message: state.pcName)
                } else {
                    ForEach(state.sections) { section in
                        VStack(alignment: .leading, spacing: DishSpace.s5) {
                            SectionHeader(title: section.title)
                            LazyVGrid(columns: columns, spacing: DishSpace.cardGap) {
                                ForEach(section.tiles) { tile in
                                    AppLibraryTileView(
                                        tile: tile,
                                        artData: artCache[tile.artKey],
                                        onPlay: { onPlay(tile.id) },
                                        onAppear: { onLoadArt(tile.id) }
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .dishGridColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
        .searchable(text: $searchQuery, placement: .toolbar, prompt: state.searchPrompt)
    }
}

private struct AppLibraryTileView: View {
    let tile: AppLibraryTileState
    let artData: Data?
    let onPlay: () -> Void
    let onAppear: () -> Void

    var body: some View {
        Button(action: onPlay) {
            ZStack(alignment: .bottomLeading) {
                tileArtwork
                    .frame(maxWidth: .infinity)
                    .frame(height: DishSize.pcCardHeightDefault)
                    .clipped()
                LinearGradient(
                    colors: [.clear, DishTheme.playOverlayScrim],
                    startPoint: .top,
                    endPoint: .bottom
                )
                HStack(spacing: DishSpace.s2) {
                    Text(tile.name)
                        .dishFont(.heading)
                        .foregroundColor(DishTheme.onSurface)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if tile.isRunning {
                        StatusDot(color: DishTheme.success)
                    }
                }
                .padding(DishSpace.s5)
            }
            .background(DishTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
            )
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.tileRadius))
        .accessibilityLabel(tile.accessibilityLabel)
        .onAppear(perform: onAppear)
    }

    @ViewBuilder
    private var tileArtwork: some View {
        if let artData, let image = NSImage(data: artData) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                DishTheme.surfaceDim
                Image(systemName: tile.symbolName)
                    .dishFont(.title)
                    .foregroundColor(DishTheme.muted)
            }
        }
    }
}

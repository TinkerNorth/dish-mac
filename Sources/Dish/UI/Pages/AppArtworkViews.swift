// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import SwiftUI

/// Per-tile off-main artwork leaf backed by the `AppArtworkCache` actor (D-104).
/// Observing state locally inside each tile keeps scroll & grid re-renders isolated.
struct AppArtworkImageView<Fallback: View>: View {
    let request: AppArtworkRequest?
    var contentMode: ContentMode = .fill
    @ViewBuilder let fallback: () -> Fallback

    @Environment(\.appArtworkLoader) private var loader
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let cgImage = image {
                Image(decorative: cgImage, scale: 2.0)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                fallback()
            }
        }
        .task(id: request) {
            guard let request else {
                image = nil
                return
            }
            let loaded = await loader.load(request)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

/// Optional cached box-art thumbnail overlay for D-91 Home Play Card tiles (D-104).
/// Renders nothing until artwork decodes off-main, keeping the default SF Symbol tile
/// untouched when no art exists and preserving constant 174/190 pt card height.
struct PlayTileArtOverlay: View {
    let connectionId: String
    let tile: PlayAppTileVisual

    @Environment(\.appArtworkLoader) private var loader
    @State private var image: CGImage?

    private var request: AppArtworkRequest? {
        guard tile.hasArt, !tile.isAllApps else { return nil }
        return AppArtworkRequest(
            connectionId: connectionId,
            appId: tile.id,
            variant: .cover,
            etag: tile.artEtag,
            maxPixelSize: 160
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let cgImage = image {
                Image(decorative: cgImage, scale: 2.0)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                LinearGradient(
                    colors: [.clear, DishTheme.artScrim],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Text(tile.name)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.artOnScrim)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .padding(.horizontal, DishSpace.s2)
                    .padding(.bottom, DishSpace.s3)
            }
        }
        .task(id: request) {
            guard let request else {
                image = nil
                return
            }
            let loaded = await loader.load(request)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishTokens
import SwiftUI

/// Framed off-main game artwork surface (D-104, D-108):
/// - Portrait art landing in a landscape container renders an ambient blurred
///   fill backdrop with centered `.fit` artwork so 2:3 box art never crops awkwardly.
/// - Missing artwork renders the deterministic 8-stop `DishFallbackPalette.stops`
///   135-degree gradient keyed by 64-bit ASCII-lowercase FNV-1a (`AppFallbackPalette`),
///   suppressed to solid `DishTheme.surface` + `DishTheme.outlineStrong` under macOS
///   Increase Contrast.
/// Kept outside `UI/Kit/` per `ImportBoundariesTests`.
struct DishFramedArtworkView: View {

    let request: AppArtworkRequest?
    let appId: String
    let monogram: String
    let symbolName: String
    let isLandscapeContainer: Bool

    @Environment(\.appArtworkLoader) private var loader
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let cgImage = image {
                loadedArtwork(cgImage)
            } else {
                fallbackArtwork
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

    @ViewBuilder
    private func loadedArtwork(_ cgImage: CGImage) -> some View {
        if needsAmbientFraming(cgImage) {
            ZStack {
                Image(decorative: cgImage, scale: 2.0)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: DishSpace.s6)
                DishTheme.artScrim
                Image(decorative: cgImage, scale: 2.0)
                    .resizable()
                    .scaledToFit()
            }
        } else {
            Image(decorative: cgImage, scale: 2.0)
                .resizable()
                .scaledToFill()
        }
    }

    private func needsAmbientFraming(_ cgImage: CGImage) -> Bool {
        guard isLandscapeContainer, cgImage.width > 0 else { return false }
        return Double(cgImage.height) / Double(cgImage.width) > 1.15
    }

    private var fallbackArtwork: some View {
        let ink = framedArtworkForegroundColors(increasedContrast: contrast == .increased)
        return ZStack {
            if contrast == .increased {
                DishTheme.surface
                    .overlay(
                        Rectangle()
                            .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
                    )
            } else {
                DishTheme.fallbackGradient(index: AppFallbackPalette.paletteIndex(for: appId))
            }
            VStack(spacing: DishSpace.s2) {
                Image(systemName: symbolName)
                    .dishFont(.title)
                    .foregroundColor(ink.symbol)
                Text(monogram)
                    .dishFont(.eyebrow)
                    .foregroundColor(ink.monogram)
            }
        }
    }
}

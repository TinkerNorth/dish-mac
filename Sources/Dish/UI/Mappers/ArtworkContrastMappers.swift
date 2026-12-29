// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Foreground colors for `DishFramedArtworkView`'s missing-artwork fallback card.
/// Fixes the `1.16:1` Light + Increase Contrast failure where light ink sat on
/// `DishTheme.surface` instead of switching to semantic `DishTheme.onSurface`.
struct FramedArtworkForegroundColors: Equatable {
    let symbol: Color
    let monogram: Color
}

func framedArtworkForegroundColors(increasedContrast: Bool) -> FramedArtworkForegroundColors {
    if increasedContrast {
        return FramedArtworkForegroundColors(symbol: DishTheme.onSurface, monogram: DishTheme.mutedStrong)
    }
    return FramedArtworkForegroundColors(symbol: DishTheme.artOnScrim, monogram: DishTheme.mutedStrong)
}

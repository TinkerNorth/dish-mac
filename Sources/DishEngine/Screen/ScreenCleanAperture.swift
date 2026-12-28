// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import Foundation

/// Normalized clean-aperture crop geometry mapping coded VideoToolbox pixel buffers
/// (for example macroblock-aligned 3840x2176) to the visible image (3840x2160).
package struct ScreenCleanAperture: Equatable, Sendable {
    package let visibleWidth: Int
    package let visibleHeight: Int
    package let uvOriginX: Float
    package let uvOriginY: Float
    package let uvSizeX: Float
    package let uvSizeY: Float

    private static func full(width: Int, height: Int) -> ScreenCleanAperture {
        ScreenCleanAperture(
            visibleWidth: max(0, width),
            visibleHeight: max(0, height),
            uvOriginX: 0,
            uvOriginY: 0,
            uvSizeX: 1,
            uvSizeY: 1
        )
    }

    package static func compute(cleanRect: CGRect, codedWidth: Int, codedHeight: Int) -> ScreenCleanAperture {
        guard codedWidth > 0, codedHeight > 0 else { return full(width: codedWidth, height: codedHeight) }
        guard cleanRect.width > 0, cleanRect.height > 0,
              cleanRect.origin.x.isFinite, cleanRect.origin.y.isFinite,
              cleanRect.width.isFinite, cleanRect.height.isFinite else
        {
            return full(width: codedWidth, height: codedHeight)
        }
        let maxW = CGFloat(codedWidth)
        let maxH = CGFloat(codedHeight)
        let clampedX = min(max(cleanRect.origin.x, 0), maxW)
        let clampedY = min(max(cleanRect.origin.y, 0), maxH)
        let clampedW = min(max(cleanRect.width, 1), maxW - clampedX)
        let clampedH = min(max(cleanRect.height, 1), maxH - clampedY)
        guard clampedW > 0, clampedH > 0 else { return full(width: codedWidth, height: codedHeight) }
        return ScreenCleanAperture(
            visibleWidth: max(1, Int(clampedW.rounded())),
            visibleHeight: max(1, Int(clampedH.rounded())),
            uvOriginX: Float(clampedX / maxW),
            uvOriginY: Float(clampedY / maxH),
            uvSizeX: Float(clampedW / maxW),
            uvSizeY: Float(clampedH / maxH)
        )
    }
}

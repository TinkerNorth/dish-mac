// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import DishTokens

/// Default D-94/D-96 Play window size: `1280 × 720`, clamped to 85% of the available
/// screen work area while preserving 16:9 aspect ratio, never below `480 × 270`.
func playWindowDefaultSize(availableFrame: CGRect?) -> CGSize {
    let minW = DishSize.playWindowMinWidth
    let minH = DishSize.playWindowMinHeight
    let baseW = DishSize.playWindowDefaultWidth
    let baseH = DishSize.playWindowDefaultHeight
    guard let frame = availableFrame, frame.width > 0, frame.height > 0 else {
        return CGSize(width: baseW, height: baseH)
    }
    let maxW = max(minW, frame.width * 0.85)
    let maxH = max(minH, frame.height * 0.85)
    let scale = min(1.0, min(maxW / baseW, maxH / baseH))
    let width = max(minW, (baseW * scale).rounded())
    let height = max(minH, (baseH * scale).rounded())
    return CGSize(width: width, height: height)
}

/// Active screen physical pixel resolution, maximum refresh rate (up to 240 Hz+),
/// and live/potential EDR HDR10 capability for Protocol 6/7/8 `viewer` negotiation
/// and D-103 `Auto (Max display)` summaries.
@MainActor
func currentDisplayMetrics(for window: NSWindow? = nil) -> ScreenDisplayMetrics {
    let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
    let displayId = screen.flatMap(cgDisplayId(for:))
    let mode = displayId.flatMap { CGDisplayCopyDisplayMode($0) }

    let scale = screen?.backingScaleFactor ?? 2.0
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let fallbackWidth = max(640, Int((frame.width * scale).rounded()))
    let fallbackHeight = max(360, Int((frame.height * scale).rounded()))
    let pixelWidth = mode.map { max(640, $0.pixelWidth) } ?? fallbackWidth
    let pixelHeight = mode.map { max(360, $0.pixelHeight) } ?? fallbackHeight

    let screenMaxFps = screen?.maximumFramesPerSecond ?? 60
    let modeFps = mode.map { Int($0.refreshRate.rounded()) } ?? 0
    let probedMaxFps = displayId.map {
        maxDisplayModeRefreshHz(displayId: $0, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    } ?? 0
    let refreshHz = max(30, min(480, max(screenMaxFps, max(modeFps, probedMaxFps))))

    let currentEdr = screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
    let potentialEdr = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
    let peakEdr = max(currentEdr, potentialEdr)
    let supportsHdr10 = peakEdr > 1.0
    let isHdrCurrentlyActive = currentEdr > 1.0
    let maxLuminanceNits: Int? = supportsHdr10
        ? min(10000, max(200, Int((peakEdr * 100.0).rounded())))
        : nil

    return ScreenDisplayMetrics(
        width: pixelWidth,
        height: pixelHeight,
        refreshHz: refreshHz,
        supportsHdr10: supportsHdr10,
        isHdrCurrentlyActive: isHdrCurrentlyActive,
        maxLuminanceNits: maxLuminanceNits
    )
}

@MainActor
private func cgDisplayId(for screen: NSScreen) -> CGDirectDisplayID? {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
    return CGDirectDisplayID(number.uint32Value)
}

private func maxDisplayModeRefreshHz(displayId: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int) -> Int {
    guard let modes = CGDisplayCopyAllDisplayModes(displayId, nil) as? [CGDisplayMode] else { return 0 }
    var best = 0
    for candidate in modes where candidate.pixelWidth == pixelWidth && candidate.pixelHeight == pixelHeight {
        let hz = Int(candidate.refreshRate.rounded())
        if hz > best {
            best = hz
        }
    }
    return best
}

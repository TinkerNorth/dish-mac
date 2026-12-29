// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishTokens
import SwiftUI

/// Clamps a restored window frame so it respects minimum dimensions (`640 × 560`)
/// and stays completely inside the active screen's `visibleFrame` (D-65, D-80).
func clampedWindowFrame(_ frame: CGRect, minSize: CGSize, visibleFrame: CGRect) -> CGRect {
    guard visibleFrame.width > 0, visibleFrame.height > 0 else { return frame }
    let targetMinWidth = min(minSize.width, visibleFrame.width)
    let targetMinHeight = min(minSize.height, visibleFrame.height)
    let width = min(max(frame.width, targetMinWidth), visibleFrame.width)
    let height = min(max(frame.height, targetMinHeight), visibleFrame.height)
    let maxOriginX = visibleFrame.maxX - width
    let maxOriginY = visibleFrame.maxY - height
    let originX = min(max(frame.origin.x, visibleFrame.minX), maxOriginX)
    let originY = min(max(frame.origin.y, visibleFrame.minY), maxOriginY)
    return CGRect(x: originX, y: originY, width: width, height: height)
}

/// AppKit window seam configuring native frame persistence (`setFrameAutosaveName`),
/// minimum window dimensions, and visible-screen clamping on launch/reopen.
struct WindowFrameRestorer: NSViewRepresentable {
    static let autosaveName = "DishMainWindow"

    func makeNSView(context _: Context) -> WindowFrameAnchorView {
        WindowFrameAnchorView()
    }

    func updateNSView(_ nsView: WindowFrameAnchorView, context _: Context) {
        nsView.configureWindowIfNeeded()
    }
}

@MainActor
final class WindowFrameAnchorView: NSView {
    private weak var configuredWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureWindowIfNeeded()
    }

    func configureWindowIfNeeded() {
        guard let window, configuredWindow !== window else { return }
        configuredWindow = window
        window.identifier = DishWindowIdentifier.main
        let minSize = NSSize(width: DishSize.windowMinWidth, height: DishSize.windowMinHeight)
        window.minSize = minSize
        if window.frameAutosaveName != WindowFrameRestorer.autosaveName {
            _ = window.setFrameUsingName(WindowFrameRestorer.autosaveName)
            window.setFrameAutosaveName(WindowFrameRestorer.autosaveName)
        }
        if let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let clamped = clampedWindowFrame(window.frame, minSize: minSize, visibleFrame: visible)
            if clamped != window.frame {
                window.setFrame(clamped, display: false)
            }
        }
    }
}

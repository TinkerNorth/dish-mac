// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Zero-copy Metal video canvas aspect-fitted onto pure black `DishTheme.pictureGround`,
/// bridging D-99 Game Mode vs. Desktop Mode pointer and scroll events cleanly.
struct PictureSurfaceView: View {

    let mailbox: ScreenFrameMailbox
    var sessionMode: ScreenSessionMode = .game
    var pointerLocked = false
    var overlayVisible = false
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void
    var onPointerAbs: @MainActor (UInt16, UInt16) -> Void = { _, _ in }
    var onPointerRel: @MainActor (Int16, Int16) -> Void = { _, _ in }
    var onMouseButton: @MainActor (UInt8, Bool) -> Void = { _, _ in }
    var onScroll: @MainActor (Int16, Int16) -> Void = { _, _ in }
    var onTopEdgeSummon: @MainActor () -> Void = {}
    var onCursorInsideChanged: @MainActor (Bool) -> Void = { _ in }
    var onDisplayMetricsChanged: @MainActor (ScreenDisplayMetrics) -> Void = { _ in }

    var body: some View {
        ZStack {
            DishTheme.pictureGround
            PictureSurfaceRepresentable(
                mailbox: mailbox,
                sessionMode: sessionMode,
                pointerLocked: pointerLocked,
                overlayVisible: overlayVisible,
                onSingleClick: onSingleClick,
                onDoubleClick: onDoubleClick,
                onPointerAbs: onPointerAbs,
                onPointerRel: onPointerRel,
                onMouseButton: onMouseButton,
                onScroll: onScroll,
                onTopEdgeSummon: onTopEdgeSummon,
                onCursorInsideChanged: onCursorInsideChanged,
                onDisplayMetricsChanged: onDisplayMetricsChanged
            )
        }
        .ignoresSafeArea()
    }
}

private struct PictureSurfaceRepresentable: NSViewRepresentable {
    let mailbox: ScreenFrameMailbox
    let sessionMode: ScreenSessionMode
    let pointerLocked: Bool
    let overlayVisible: Bool
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void
    let onPointerAbs: @MainActor (UInt16, UInt16) -> Void
    let onPointerRel: @MainActor (Int16, Int16) -> Void
    let onMouseButton: @MainActor (UInt8, Bool) -> Void
    let onScroll: @MainActor (Int16, Int16) -> Void
    let onTopEdgeSummon: @MainActor () -> Void
    let onCursorInsideChanged: @MainActor (Bool) -> Void
    let onDisplayMetricsChanged: @MainActor (ScreenDisplayMetrics) -> Void

    func makeNSView(context _: Context) -> PictureMetalHostView {
        let view = PictureMetalHostView(
            mailbox: mailbox,
            onSingleClick: onSingleClick,
            onDoubleClick: onDoubleClick,
            callbacks: makeCallbacks()
        )
        view.updateMode(
            sessionMode: sessionMode,
            pointerLocked: pointerLocked,
            overlayVisible: overlayVisible,
            callbacks: makeCallbacks()
        )
        return view
    }

    func updateNSView(_ nsView: PictureMetalHostView, context _: Context) {
        nsView.updateMode(
            sessionMode: sessionMode,
            pointerLocked: pointerLocked,
            overlayVisible: overlayVisible,
            callbacks: makeCallbacks()
        )
    }

    private func makeCallbacks() -> PictureMetalHostView.InputCallbacks {
        PictureMetalHostView.InputCallbacks(
            onPointerAbs: onPointerAbs,
            onPointerRel: onPointerRel,
            onMouseButton: onMouseButton,
            onScroll: onScroll,
            onTopEdgeSummon: onTopEdgeSummon,
            onCursorInsideChanged: onCursorInsideChanged,
            onDisplayMetricsChanged: onDisplayMetricsChanged
        )
    }
}

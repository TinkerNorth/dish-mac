// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Zero-copy Metal video canvas aspect-fitted onto pure black `DishTheme.pictureGround`.
struct PictureSurfaceView: View {

    let mailbox: ScreenFrameMailbox
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    var body: some View {
        ZStack {
            DishTheme.pictureGround
            PictureSurfaceRepresentable(
                mailbox: mailbox,
                onSingleClick: onSingleClick,
                onDoubleClick: onDoubleClick
            )
        }
        .ignoresSafeArea()
    }
}

private struct PictureSurfaceRepresentable: NSViewRepresentable {
    let mailbox: ScreenFrameMailbox
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context _: Context) -> PictureMetalHostView {
        PictureMetalHostView(
            mailbox: mailbox,
            onSingleClick: onSingleClick,
            onDoubleClick: onDoubleClick
        )
    }

    func updateNSView(_: PictureMetalHostView, context _: Context) {}
}

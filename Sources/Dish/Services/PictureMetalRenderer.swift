// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Main-actor coordinator for one off-main RT Metal presentation thread
// (`ScreenRenderThread` + `PictureRenderCore`): configures initial `CAMetalLayer`
// defaults prior to spawning the RT thread and routes rate/EDR/redraw updates
// atomically through `ScreenFrameMailbox`.

import AppKit
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Main-actor coordinator for one off-main RT Metal presentation thread.
@MainActor
final class PictureMetalRenderer {

    private let mailbox: ScreenFrameMailbox
    private var renderThread: ScreenRenderThread?

    init(mailbox: ScreenFrameMailbox) {
        self.mailbox = mailbox
    }

    func attach(to layer: CAMetalLayer, maxFramesPerSecond: Int, displaySupportsEdr: Bool = false) {
        detach()
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.displaySyncEnabled = mailbox.pacingMode != .lowestLatency
        layer.backgroundColor = NSColor(DishTheme.pictureGround).cgColor
        PictureRenderCore.applySurfaceConfig(PictureSurfaceMode.sdrNv12.config, to: layer)

        mailbox.displaySupportsEdr = displaySupportsEdr
        mailbox.markNeedsRedraw()

        let layerBox = Mailbox<CAMetalLayer>()
        layerBox.post(layer)

        let thread = ScreenRenderThread(refreshHz: maxFramesPerSecond)
        let frameMailbox = mailbox
        thread.start(
            setup: { layerBox.take().flatMap { PictureRenderCore.build(layer: $0) } },
            tick: { $0?.tick(mailbox: frameMailbox) },
            teardown: { core in
                core?.teardown()
                core = nil
            }
        )
        renderThread = thread
        mailbox.setRenderWake { [weak thread] in thread?.wake() }
        thread.wake()
    }

    func updateFrameRate(maxFramesPerSecond: Int) {
        renderThread?.updateRefreshRate(maxFramesPerSecond)
    }

    func updateDisplayEdr(supported: Bool) {
        mailbox.displaySupportsEdr = supported
    }

    func markNeedsRedraw() {
        mailbox.markNeedsRedraw()
    }

    func detach() {
        mailbox.setRenderWake(nil)
        renderThread?.stop()
        renderThread = nil
    }

    /// Compiles all video and hardware-cursor Metal pipelines against the system GPU.
    nonisolated static func verifyPipelinesCompile() -> Bool {
        guard let core = PictureRenderCore.build(layer: CAMetalLayer()) else { return false }
        return core.cursorSdrPipeline != nil && core.cursorHdrPipeline != nil
    }
}

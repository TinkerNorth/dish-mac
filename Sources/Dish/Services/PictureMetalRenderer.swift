// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Main-actor coordinator for one off-main RT Metal presentation thread
// (`ScreenRenderThread` + `PictureRenderCore`): owns ALL `CAMetalLayer`
// property mutations strictly on `@MainActor` (`ERR-WIRE-16`) via atomic
// `PictureRenderControl` and routes rate/EDR/redraw updates through
// `ScreenFrameMailbox`.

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
    private var control: PictureRenderControl?
    private weak var attachedLayer: CAMetalLayer?

    init(mailbox: ScreenFrameMailbox) {
        self.mailbox = mailbox
    }

    func attach(to layer: CAMetalLayer, maxFramesPerSecond: Int, displaySupportsEdr: Bool = false) {
        detach()
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let initialSync = mailbox.pacingMode != .lowestLatency
        configureInitialLayer(layer, device: device, displaySync: initialSync)
        mailbox.displaySupportsEdr = displaySupportsEdr
        mailbox.markNeedsRedraw()
        attachedLayer = layer

        let renderControl = makeRenderControl(initialSync: initialSync)
        control = renderControl

        let layerBox = Mailbox<CAMetalLayer>()
        layerBox.post(layer)
        let thread = ScreenRenderThread(refreshHz: maxFramesPerSecond)
        let frameMailbox = mailbox
        thread.start(
            setup: {
                guard let targetDevice = MTLCreateSystemDefaultDevice(),
                      let targetLayer = layerBox.take() else { return nil }
                return PictureRenderCore.build(device: targetDevice, layer: targetLayer)
            },
            tick: { $0?.tick(mailbox: frameMailbox, control: renderControl) },
            teardown: { core in
                core?.teardown()
                core = nil
            }
        )
        renderThread = thread
        mailbox.setRenderWake { [weak thread] in thread?.wake() }
        thread.wake()
    }

    private func configureInitialLayer(_ layer: CAMetalLayer, device: MTLDevice, displaySync: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.device = device
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.displaySyncEnabled = displaySync
        layer.backgroundColor = NSColor(DishTheme.pictureGround).cgColor
        CATransaction.commit()
        PictureRenderCore.applySurfaceConfig(PictureSurfaceMode.sdrNv12.config, to: layer)
    }

    private func makeRenderControl(initialSync: Bool) -> PictureRenderControl {
        PictureRenderControl(
            initialMode: .sdrNv12,
            initialDisplaySync: initialSync
        ) { [weak self] mode, displaySync, hdrMetadata, hdrGen in
            self?.applyMainActorLayerSync(
                mode: mode,
                displaySync: displaySync,
                hdrMetadata: hdrMetadata,
                hdrMetadataGen: hdrGen
            )
        }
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
        control = nil
        attachedLayer = nil
    }

    /// Compiles all video and hardware-cursor Metal pipelines against the system GPU.
    nonisolated static func verifyPipelinesCompile() -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(),
              let core = PictureRenderCore.build(device: device, layer: CAMetalLayer()) else { return false }
        return core.cursorSdrPipeline != nil && core.cursorHdrPipeline != nil
    }

    private func applyMainActorLayerSync(
        mode: PictureSurfaceMode,
        displaySync: Bool,
        hdrMetadata: MoonlightHdrMetadata?,
        hdrMetadataGen: Int64
    ) {
        guard let layer = attachedLayer, let control else { return }
        PictureRenderCore.applyLayerConfig(
            config: mode.config,
            drawableSize: layer.drawableSize,
            contentsScale: layer.contentsScale,
            displaySyncEnabled: displaySync,
            hdrMetadata: hdrMetadata,
            to: layer
        )
        control.noteApplied(mode: mode, displaySync: displaySync, hdrMetadataGen: hdrMetadataGen)
        mailbox.markNeedsRedraw()
    }
}

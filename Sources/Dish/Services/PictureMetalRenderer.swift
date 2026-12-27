// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy Metal renderer for protocol-6 NV12 (`420v`, 8-bit BT.709) and
// P010 (`x420`, 10-bit BT.2020 PQ HDR10) `IOSurface`-backed `CVPixelBuffer`
// frames: `CAMetalLayer`, `CVMetalTextureCache`, aspect-fit over `#000000`,
// dynamic EDR (`CGColorSpace.itur_2100_PQ` + `.bgr10a2Unorm`) with automatic
// SDR tone-mapping fallback, reused `MTLRenderPassDescriptor`, per-frame
// `autoreleasepool`, and ProMotion 120 Hz pacing via `CAMetalDisplayLink`.

import AppKit
import CoreVideo
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Uniforms passed to the aspect-fit vertex shader (`scaleX`, `scaleY`).
private struct PictureQuadUniforms {
    var scaleX: Float
    var scaleY: Float
}

private struct BoundYCbCrTextures {
    let luma: MTLTexture
    let chroma: MTLTexture
    let lumaRef: CVMetalTexture
    let chromaRef: CVMetalTexture
}

/// Zero-copy NV12 / P010 Metal renderer bound to one `CAMetalLayer`.
/// Owned by `@MainActor PictureMetalHostView` and driven on the `.main` RunLoop.
final class PictureMetalRenderer: NSObject, CAMetalDisplayLinkDelegate {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let sdrPipeline: MTLRenderPipelineState
    private let hdr10PqPipeline: MTLRenderPipelineState
    private let hdr10ToSdrPipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private let mailbox: ScreenFrameMailbox
    private weak var metalLayer: CAMetalLayer?
    private var displayLink: CAMetalDisplayLink?
    private var currentFrame: ScreenDecodedFrame?
    private var activeSurfaceMode: PictureSurfaceMode = .sdrNv12
    private var displaySupportsEdr = false
    private var lastDrawnDrawableSize: CGSize = .zero
    private var needsRedraw = true
    private var framesSinceCacheFlush = 0
    private static let cacheFlushIntervalFrames = 60

    init?(mailbox: ScreenFrameMailbox) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: PictureMetalShaders.source, options: nil),
              let vertexFn = library.makeFunction(name: "pictureVertex"),
              let sdr = Self.makePipeline(device: device, library: library, vertex: vertexFn, config: PictureSurfaceMode.sdrNv12.config),
              let hdrPq = Self.makePipeline(
                  device: device,
                  library: library,
                  vertex: vertexFn,
                  config: PictureSurfaceMode.hdr10Passthrough.config
              ),
              let hdrSdr = Self.makePipeline(
                  device: device,
                  library: library,
                  vertex: vertexFn,
                  config: PictureSurfaceMode.hdr10ToneMappedToSdr.config
              ) else
        {
            return nil
        }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else
        {
            return nil
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)

        self.device = device
        commandQueue = queue
        sdrPipeline = sdr
        hdr10PqPipeline = hdrPq
        hdr10ToSdrPipeline = hdrSdr
        textureCache = cache
        renderPassDescriptor = pass
        self.mailbox = mailbox
        super.init()
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        vertex: MTLFunction,
        config: PictureSurfaceConfig
    ) -> MTLRenderPipelineState? {
        guard let fragmentFn = library.makeFunction(name: config.fragmentFunctionName) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragmentFn
        desc.colorAttachments[0].pixelFormat = config.layerPixelFormat
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    func attach(to layer: CAMetalLayer, maxFramesPerSecond: Int, displaySupportsEdr: Bool = false) {
        detach()
        self.displaySupportsEdr = displaySupportsEdr
        activeSurfaceMode = .sdrNv12
        layer.device = device
        layer.framebufferOnly = true
        layer.displaySyncEnabled = true
        layer.backgroundColor = NSColor(DishTheme.pictureGround).cgColor
        applySurfaceConfig(PictureSurfaceMode.sdrNv12.config, to: layer)
        metalLayer = layer

        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        updateFrameRate(maxFramesPerSecond: maxFramesPerSecond, link: link)
        link.add(to: .main, forMode: .common)
        displayLink = link
        needsRedraw = true
    }

    func updateFrameRate(maxFramesPerSecond: Int) {
        if let link = displayLink {
            updateFrameRate(maxFramesPerSecond: maxFramesPerSecond, link: link)
        }
    }

    func updateDisplayEdr(supported: Bool) {
        guard displaySupportsEdr != supported else { return }
        displaySupportsEdr = supported
        needsRedraw = true
    }

    func markNeedsRedraw() {
        needsRedraw = true
    }

    func detach() {
        displayLink?.invalidate()
        displayLink = nil
        metalLayer = nil
        currentFrame = nil
        framesSinceCacheFlush = 0
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    func metalDisplayLink(_: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        autoreleasepool {
            if let fresh = mailbox.takeLatest() {
                currentFrame = fresh
                needsRedraw = true
            }
            if let layerSize = metalLayer?.drawableSize,
               layerSize.width > 0,
               layerSize.height > 0,
               layerSize != lastDrawnDrawableSize
            {
                needsRedraw = true
            }
            guard needsRedraw else { return }
            render(drawable: update.drawable)
        }
    }

    private func updateFrameRate(maxFramesPerSecond: Int, link: CAMetalDisplayLink) {
        let ceiling = Float(max(60, min(240, maxFramesPerSecond)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: ceiling, preferred: ceiling)
    }

    private func render(drawable: CAMetalDrawable) {
        let startTime = CACurrentMediaTime()
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        let desiredMode = PictureSurfaceMode.select(
            isHdr10Frame: currentFrame?.isHdr10 ?? false,
            displaySupportsEdr: displaySupportsEdr
        )
        let config = desiredMode.config
        if desiredMode != activeSurfaceMode, let layer = metalLayer {
            activeSurfaceMode = desiredMode
            applySurfaceConfig(config, to: layer)
        }
        // Wait one tick after a layer pixel-format transition so the drawable matches the pipeline.
        guard drawable.texture.pixelFormat == config.layerPixelFormat else {
            needsRedraw = true
            return
        }

        lastDrawnDrawableSize = drawableSize
        needsRedraw = false

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        defer { renderPassDescriptor.colorAttachments[0].texture = nil }

        let boundFrame = encodeCurrentFrame(
            into: commandBuffer,
            drawableSize: drawableSize,
            mode: desiredMode,
            config: config
        )
        if let boundFrame {
            retainTexturesUntilCompletion(commandBuffer: commandBuffer, frame: boundFrame.frame, bound: boundFrame.bound)
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        framesSinceCacheFlush += 1
        if framesSinceCacheFlush >= Self.cacheFlushIntervalFrames {
            framesSinceCacheFlush = 0
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        let elapsedUs = Int(max(0, ((CACurrentMediaTime() - startTime) * 1_000_000).rounded()))
        mailbox.recordRenderDurationUs(elapsedUs)
    }

    private func encodeCurrentFrame(
        into commandBuffer: MTLCommandBuffer,
        drawableSize: CGSize,
        mode: PictureSurfaceMode,
        config: PictureSurfaceConfig
    ) -> (frame: ScreenDecodedFrame, bound: BoundYCbCrTextures)? {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return nil }
        defer { encoder.endEncoding() }
        guard let frame = currentFrame,
              let bound = makeTextures(from: frame.pixelBuffer, config: config) else
        {
            return nil
        }
        var uniforms = aspectFitUniforms(
            videoWidth: frame.width,
            videoHeight: frame.height,
            drawableWidth: Int(drawableSize.width),
            drawableHeight: Int(drawableSize.height)
        )
        encoder.setRenderPipelineState(pipelineState(for: mode))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PictureQuadUniforms>.stride, index: 0)
        encoder.setFragmentTexture(bound.luma, index: 0)
        encoder.setFragmentTexture(bound.chroma, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        return (frame, bound)
    }

    private func pipelineState(for mode: PictureSurfaceMode) -> MTLRenderPipelineState {
        switch mode {
        case .sdrNv12: sdrPipeline
        case .hdr10Passthrough: hdr10PqPipeline
        case .hdr10ToneMappedToSdr: hdr10ToSdrPipeline
        }
    }

    private func applySurfaceConfig(_ config: PictureSurfaceConfig, to layer: CAMetalLayer) {
        layer.pixelFormat = config.layerPixelFormat
        layer.wantsExtendedDynamicRangeContent = config.wantsExtendedDynamicRange
        layer.colorspace = CGColorSpace(name: config.colorSpace.cgColorSpaceName)
    }

    private func retainTexturesUntilCompletion(
        commandBuffer: MTLCommandBuffer,
        frame: ScreenDecodedFrame,
        bound: BoundYCbCrTextures
    ) {
        let lumaBits = Int(bitPattern: Unmanaged<AnyObject>.passRetained(bound.lumaRef).toOpaque())
        let chromaBits = Int(bitPattern: Unmanaged<AnyObject>.passRetained(bound.chromaRef).toOpaque())
        commandBuffer.addCompletedHandler { _ in
            _ = frame
            if let ptr = UnsafeRawPointer(bitPattern: lumaBits) {
                Unmanaged<AnyObject>.fromOpaque(ptr).release()
            }
            if let ptr = UnsafeRawPointer(bitPattern: chromaBits) {
                Unmanaged<AnyObject>.fromOpaque(ptr).release()
            }
        }
    }

    private func makeTextures(from pixelBuffer: CVPixelBuffer, config: PictureSurfaceConfig) -> BoundYCbCrTextures? {
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard width > 0, height > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let lumaFormat: MTLPixelFormat = is10Bit ? .r16Unorm : config.lumaPixelFormat
        let chromaFormat: MTLPixelFormat = is10Bit ? .rg16Unorm : config.chromaPixelFormat

        var lumaRef: CVMetalTexture?
        let yStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            lumaFormat,
            width,
            height,
            0,
            &lumaRef
        )
        var chromaRef: CVMetalTexture?
        let uvStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            chromaFormat,
            chromaWidth,
            chromaHeight,
            1,
            &chromaRef
        )
        guard yStatus == kCVReturnSuccess,
              uvStatus == kCVReturnSuccess,
              let lumaRef,
              let chromaRef,
              let lumaTex = CVMetalTextureGetTexture(lumaRef),
              let chromaTex = CVMetalTextureGetTexture(chromaRef) else
        {
            return nil
        }
        return BoundYCbCrTextures(luma: lumaTex, chroma: chromaTex, lumaRef: lumaRef, chromaRef: chromaRef)
    }

    private func aspectFitUniforms(
        videoWidth: Int,
        videoHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int
    ) -> PictureQuadUniforms {
        guard videoWidth > 0, videoHeight > 0, drawableWidth > 0, drawableHeight > 0 else {
            return PictureQuadUniforms(scaleX: 1, scaleY: 1)
        }
        let videoAspect = Float(videoWidth) / Float(videoHeight)
        let viewAspect = Float(drawableWidth) / Float(drawableHeight)
        if videoAspect > viewAspect {
            return PictureQuadUniforms(scaleX: 1, scaleY: viewAspect / videoAspect)
        }
        return PictureQuadUniforms(scaleX: videoAspect / viewAspect, scaleY: 1)
    }
}

/// AppKit `NSView` hosting a `CAMetalLayer` driven by `PictureMetalRenderer`.
@MainActor
final class PictureMetalHostView: NSView {

    private let renderer: PictureMetalRenderer?
    private let onSingleClick: () -> Void
    private let onDoubleClick: () -> Void
    private var screenObserver: NSObjectProtocol?
    private var pendingSingleClick: DispatchWorkItem?

    init(
        mailbox: ScreenFrameMailbox,
        onSingleClick: @escaping () -> Void = {},
        onDoubleClick: @escaping () -> Void
    ) {
        renderer = PictureMetalRenderer(mailbox: mailbox)
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeScreenObserver()
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        guard let window, let metalLayer = layer as? CAMetalLayer else {
            renderer?.detach()
            return
        }
        syncLayerMetrics(metalLayer: metalLayer, screen: window.screen)
        renderer?.attach(
            to: metalLayer,
            maxFramesPerSecond: window.screen?.maximumFramesPerSecond ?? 60,
            displaySupportsEdr: Self.screenSupportsEdr(window.screen)
        )
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let win = self.window, let ml = layer as? CAMetalLayer else { return }
                syncLayerMetrics(metalLayer: ml, screen: win.screen)
                renderer?.updateFrameRate(maxFramesPerSecond: win.screen?.maximumFramesPerSecond ?? 60)
                renderer?.updateDisplayEdr(supported: Self.screenSupportsEdr(win.screen))
            }
        }
    }

    override func layout() {
        super.layout()
        if let metalLayer = layer as? CAMetalLayer {
            syncLayerMetrics(metalLayer: metalLayer, screen: window?.screen)
            renderer?.markNeedsRedraw()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let metalLayer = layer as? CAMetalLayer {
            syncLayerMetrics(metalLayer: metalLayer, screen: window?.screen)
            renderer?.markNeedsRedraw()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onDoubleClick()
        } else if event.clickCount == 1 {
            pendingSingleClick?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.pendingSingleClick = nil
                self?.onSingleClick()
            }
            pendingSingleClick = item
            let delay = min(max(NSEvent.doubleClickInterval, 0.15), 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            super.mouseDown(with: event)
        }
    }

    private static func screenSupportsEdr(_ screen: NSScreen?) -> Bool {
        (screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0) > 1.0
    }

    private func syncLayerMetrics(metalLayer: CAMetalLayer, screen: NSScreen?) {
        let scale = screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let pixelSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != pixelSize {
            metalLayer.drawableSize = pixelSize
        }
    }

    private func removeScreenObserver() {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }
}

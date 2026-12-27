// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy, off-main RT Metal renderer for Protocol 6/7 NV12 (8-bit BT.709),
// YUV 4:4:4, and P010 (10-bit BT.2020 PQ HDR10) `IOSurface`-backed
// `CVPixelBuffer` frames: runs exclusively on `ScreenRenderThread`
// (`ThreadRole.videoRender` + `THREAD_TIME_CONSTRAINT_POLICY`) with
// `maximumDrawableCount = 2`, adaptive `displaySyncEnabled` (`false` in
// Lowest Latency mode), dynamic EDR (`preferredDynamicRange = .high` on
// macOS 26+ / `wantsExtendedDynamicRangeContent`), hardware cursor (`0x07`)
// GPU compositing, and off-main `MTLLibrary` compilation.

import AppKit
import CoreVideo
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Uniforms passed to the aspect-fit vertex shader (`scaleX`, `scaleY`).
private struct PictureQuadUniforms {
    var scaleX: Float
    var scaleY: Float
}

/// Uniforms passed to the hardware cursor quad shader in NDC.
private struct CursorQuadUniforms {
    var originNdc: SIMD2<Float>
    var sizeNdc: SIMD2<Float>
}

private struct BoundYCbCrTextures {
    let luma: MTLTexture
    let chroma: MTLTexture
    let lumaRef: CVMetalTexture
    let chromaRef: CVMetalTexture
}

/// Compiled Metal resources created and owned exclusively on `ScreenRenderThread`.
private struct PictureRenderCore {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let sdrPipeline: MTLRenderPipelineState
    let hdr10PqPipeline: MTLRenderPipelineState
    let hdr10ToSdrPipeline: MTLRenderPipelineState
    let cursorSdrPipeline: MTLRenderPipelineState?
    let cursorHdrPipeline: MTLRenderPipelineState?
    let textureCache: CVMetalTextureCache
    let renderPassDescriptor: MTLRenderPassDescriptor
    let layer: CAMetalLayer

    var currentFrame: ScreenDecodedFrame?
    var currentCursor: ScreenCursorState?
    var cursorTexture: MTLTexture?
    var uploadedCursorGen: UInt16 = 0
    var activeSurfaceMode: PictureSurfaceMode = .sdrNv12
    var activeDisplaySync = true
    var lastDrawnDrawableSize: CGSize = .zero
    var needsRedraw = true
    var framesSinceCacheFlush = 0
    private static let cacheFlushIntervalFrames = 60

    static func build(layer: CAMetalLayer) -> PictureRenderCore? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: PictureMetalShaders.source, options: nil),
              let vertexFn = library.makeFunction(name: "pictureVertex"),
              let sdr = makePipeline(device: device, library: library, vertex: vertexFn, config: PictureSurfaceMode.sdrNv12.config),
              let hdrPq = makePipeline(
                  device: device,
                  library: library,
                  vertex: vertexFn,
                  config: PictureSurfaceMode.hdr10Passthrough.config
              ),
              let hdrSdr = makePipeline(
                  device: device,
                  library: library,
                  vertex: vertexFn,
                  config: PictureSurfaceMode.hdr10ToneMappedToSdr.config
              ) else { return nil }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.device = device
        CATransaction.commit()

        return PictureRenderCore(
            device: device,
            commandQueue: queue,
            sdrPipeline: sdr,
            hdr10PqPipeline: hdrPq,
            hdr10ToSdrPipeline: hdrSdr,
            cursorSdrPipeline: makeCursorPipeline(device: device, library: library, pixelFormat: .bgra8Unorm),
            cursorHdrPipeline: makeCursorPipeline(device: device, library: library, pixelFormat: .bgr10a2Unorm),
            textureCache: cache,
            renderPassDescriptor: pass,
            layer: layer
        )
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

    private static func makeCursorPipeline(
        device: MTLDevice,
        library: MTLLibrary,
        pixelFormat: MTLPixelFormat
    ) -> MTLRenderPipelineState? {
        guard let vertexFn = library.makeFunction(name: "cursorVertex"),
              let fragmentFn = library.makeFunction(name: "cursorFragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFn
        desc.fragmentFunction = fragmentFn
        let attachment = desc.colorAttachments[0]
        attachment?.pixelFormat = pixelFormat
        attachment?.isBlendingEnabled = true
        attachment?.rgbBlendOperation = .add
        attachment?.alphaBlendOperation = .add
        attachment?.sourceRGBBlendFactor = .sourceAlpha
        attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    mutating func tick(mailbox: ScreenFrameMailbox) {
        if let fresh = mailbox.takeLatest() {
            currentFrame = fresh
            needsRedraw = true
        }
        if let cursor = mailbox.takeLatestCursor() {
            currentCursor = cursor
            uploadCursorIfNeeded(cursor)
            needsRedraw = true
        }
        if mailbox.consumeRedrawRequest() {
            needsRedraw = true
        }
        let layerSize = layer.drawableSize
        if layerSize.width > 0, layerSize.height > 0, layerSize != lastDrawnDrawableSize {
            needsRedraw = true
        }
        let desiredSync = mailbox.pacingMode != .lowestLatency
        if desiredSync != activeDisplaySync {
            activeDisplaySync = desiredSync
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.displaySyncEnabled = desiredSync
            CATransaction.commit()
            needsRedraw = true
        }
        guard needsRedraw, layerSize.width > 0, layerSize.height > 0, let drawable = layer.nextDrawable() else { return }
        render(drawable: drawable, mailbox: mailbox)
    }

    mutating func teardown() {
        currentFrame = nil
        currentCursor = nil
        cursorTexture = nil
        framesSinceCacheFlush = 0
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    private mutating func render(drawable: CAMetalDrawable, mailbox: ScreenFrameMailbox) {
        let startTime = CACurrentMediaTime()
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        let desiredMode = PictureSurfaceMode.select(
            isHdr10Frame: currentFrame?.isHdr10 ?? false,
            displaySupportsEdr: mailbox.displaySupportsEdr
        )
        let config = desiredMode.config
        if desiredMode != activeSurfaceMode {
            activeSurfaceMode = desiredMode
            Self.applySurfaceConfig(config, to: layer)
        }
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
        encodeHardwareCursor(encoder: encoder, frame: frame, fit: uniforms, mode: mode)
        return (frame, bound)
    }

    private func encodeHardwareCursor(
        encoder: MTLRenderCommandEncoder,
        frame: ScreenDecodedFrame,
        fit: PictureQuadUniforms,
        mode: PictureSurfaceMode
    ) {
        guard let cursor = currentCursor,
              cursor.visible,
              let cursorTex = cursorTexture,
              cursor.rgbaWidth > 0,
              cursor.rgbaHeight > 0,
              frame.width > 0,
              frame.height > 0,
              let pipeline = mode == .hdr10Passthrough ? cursorHdrPipeline : cursorSdrPipeline else
        {
            return
        }
        let normX = Float(cursor.x - cursor.hotspotX) / Float(frame.width)
        let normY = Float(cursor.y - cursor.hotspotY) / Float(frame.height)
        let normW = Float(cursor.rgbaWidth) / Float(frame.width)
        let normH = Float(cursor.rgbaHeight) / Float(frame.height)
        var uniforms = CursorQuadUniforms(
            originNdc: SIMD2<Float>((normX * 2.0 - 1.0) * fit.scaleX, (1.0 - normY * 2.0) * fit.scaleY),
            sizeNdc: SIMD2<Float>(normW * 2.0 * fit.scaleX, normH * 2.0 * fit.scaleY)
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<CursorQuadUniforms>.stride, index: 0)
        encoder.setFragmentTexture(cursorTex, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private mutating func uploadCursorIfNeeded(_ cursor: ScreenCursorState) {
        guard let bytes = cursor.rgbaBytes,
              cursor.rgbaWidth > 0,
              cursor.rgbaHeight > 0,
              bytes.count == cursor.rgbaWidth * cursor.rgbaHeight * 4 else
        {
            if cursor.standardShape != nil {
                cursorTexture = nil
            }
            return
        }
        if cursor.shapeGen == uploadedCursorGen, cursorTexture != nil {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: cursor.rgbaWidth,
            height: cursor.rgbaHeight,
            mipmapped: false
        )
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc) else { return }
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, cursor.rgbaWidth, cursor.rgbaHeight),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: cursor.rgbaWidth * 4
            )
        }
        cursorTexture = texture
        uploadedCursorGen = cursor.shapeGen
    }

    private func pipelineState(for mode: PictureSurfaceMode) -> MTLRenderPipelineState {
        switch mode {
        case .sdrNv12: sdrPipeline
        case .hdr10Passthrough: hdr10PqPipeline
        case .hdr10ToneMappedToSdr: hdr10ToSdrPipeline
        }
    }

    static func applySurfaceConfig(_ config: PictureSurfaceConfig, to layer: CAMetalLayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.pixelFormat = config.layerPixelFormat
        layer.wantsExtendedDynamicRangeContent = config.wantsExtendedDynamicRange
        if #available(macOS 26.0, *) {
            layer.preferredDynamicRange = config.wantsExtendedDynamicRange ? .high : .standard
        }
        layer.colorspace = CGColorSpace(name: config.colorSpace.cgColorSpaceName)
        CATransaction.commit()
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
}

private extension PictureRenderCore {
    func makeTextures(from pixelBuffer: CVPixelBuffer, config: PictureSurfaceConfig) -> BoundYCbCrTextures? {
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard width > 0, height > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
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

    func aspectFitUniforms(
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

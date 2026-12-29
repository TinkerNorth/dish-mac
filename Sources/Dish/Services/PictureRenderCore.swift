// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Thread-owned Metal render core running exclusively on `ScreenRenderThread`
// (`ThreadRole.videoRender`): zero-copy NV12 / P010 / YUV 4:4:4 `IOSurface`
// presentation, `@MainActor`-delegated `CAMetalLayer` mode switching
// (`ERR-WIRE-16`: zero `CAMetalLayer` reads or mutations off-main), and
// inline `PictureCursorCompositor` overlay.

import CoreVideo
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Uniforms passed to the aspect-fit vertex shader (`scaleX/Y` and clean-aperture UV sub-rect).
struct PictureQuadUniforms {
    var scaleX: Float
    var scaleY: Float
    var uvOriginX: Float = 0
    var uvOriginY: Float = 0
    var uvSizeX: Float = 1
    var uvSizeY: Float = 1
}

/// Uniforms passed to the hardware cursor quad shader in NDC.
struct CursorQuadUniforms {
    var originNdc: SIMD2<Float>
    var sizeNdc: SIMD2<Float>
}

struct BoundYCbCrTextures {
    let luma: MTLTexture
    let chroma: MTLTexture
    let lumaRef: CVMetalTexture
    let chromaRef: CVMetalTexture
}

/// Compiled Metal resources created and owned exclusively on `ScreenRenderThread`.
struct PictureRenderCore {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let sdrPipeline: MTLRenderPipelineState
    let hdr10PqPipeline: MTLRenderPipelineState
    let hdr10ToSdrPipeline: MTLRenderPipelineState
    let textureCache: CVMetalTextureCache
    let renderPassDescriptor: MTLRenderPassDescriptor
    let layer: CAMetalLayer

    var currentFrame: ScreenDecodedFrame?
    var cursor: PictureCursorCompositor

    var cursorSdrPipeline: MTLRenderPipelineState? {
        cursor.sdrPipeline
    }

    var cursorHdrPipeline: MTLRenderPipelineState? {
        cursor.hdrPipeline
    }

    var lastRequestedSize: CGSize = .zero
    var lastRequestedScale: Double = 0
    var lastDrawnDrawableSize: CGSize = .zero
    var needsRedraw = true
    var framesSinceCacheFlush = 0
    private static let cacheFlushIntervalFrames = 60

    /// Builds Metal pipelines on `device` without touching any `CAMetalLayer` property.
    static func build(device: MTLDevice, layer: CAMetalLayer) -> PictureRenderCore? {
        guard let queue = device.makeCommandQueue(),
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

        let cursorCompositor = PictureCursorCompositor(
            sdrPipeline: makeCursorPipeline(device: device, library: library, pixelFormat: .bgra8Unorm, fragmentName: "cursorFragment"),
            hdrPipeline: makeCursorPipeline(device: device, library: library, pixelFormat: .bgr10a2Unorm, fragmentName: "cursorPqFragment")
        )

        return PictureRenderCore(
            device: device,
            commandQueue: queue,
            sdrPipeline: sdr,
            hdr10PqPipeline: hdrPq,
            hdr10ToSdrPipeline: hdrSdr,
            textureCache: cache,
            renderPassDescriptor: pass,
            layer: layer,
            cursor: cursorCompositor
        )
    }

    mutating func tick(mailbox: ScreenFrameMailbox, control: PictureRenderControl) {
        // APP-EDGE-26 / APP-EDGE-28: pause GPU work immediately when occluded or display asleep.
        guard !mailbox.isRenderPaused else { return }
        if let fresh = mailbox.takeLatest() {
            currentFrame = fresh
            needsRedraw = true
        }
        if let freshCursor = mailbox.takeLatestCursor() {
            cursor.update(freshCursor, device: device)
            needsRedraw = true
        }
        if mailbox.consumeRedrawRequest() {
            needsRedraw = true
        }

        let metrics = mailbox.desiredDrawableMetrics
        let requestedSize = CGSize(width: metrics.widthPx, height: metrics.heightPx)
        if requestedSize != lastRequestedSize || abs(metrics.backingScale - lastRequestedScale) > 0.001 {
            lastRequestedSize = requestedSize
            lastRequestedScale = metrics.backingScale
            needsRedraw = true
        }

        let desiredMode = PictureSurfaceMode.select(
            isHdr10Frame: currentFrame?.isHdr10 ?? false,
            displaySupportsEdr: mailbox.displaySupportsEdr
        )
        let appliedMode = control.appliedMode
        syncLayerConfigViaMainActorIfNeeded(desiredMode: desiredMode, mailbox: mailbox, control: control)
        guard !PictureRenderModePolicy.shouldSkipDraw(desired: desiredMode, applied: appliedMode),
              needsRedraw,
              requestedSize.width > 0,
              requestedSize.height > 0,
              let drawable = layer.nextDrawable() else { return }
        render(drawable: drawable, mode: appliedMode, mailbox: mailbox)
    }

    mutating func teardown() {
        currentFrame = nil
        cursor.reset()
        framesSinceCacheFlush = 0
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    private func syncLayerConfigViaMainActorIfNeeded(
        desiredMode: PictureSurfaceMode,
        mailbox: ScreenFrameMailbox,
        control: PictureRenderControl
    ) {
        let desiredSync = mailbox.pacingMode != .lowestLatency
        let (hdrMetadata, hdrMetadataGen) = mailbox.currentHdrMetadata
        let hdrMetaChanged = desiredMode == .hdr10Passthrough
            && hdrMetadataGen >= 0
            && hdrMetadataGen != control.appliedHdrMetadataGen
        if desiredMode != control.appliedMode || desiredSync != control.appliedDisplaySync || hdrMetaChanged {
            control.requestSyncIfNeeded(
                desiredMode: desiredMode,
                desiredDisplaySync: desiredSync,
                hdrMetadata: hdrMetadata,
                hdrMetadataGen: hdrMetadataGen
            )
        }
    }

    private mutating func render(
        drawable: CAMetalDrawable,
        mode: PictureSurfaceMode,
        mailbox: ScreenFrameMailbox
    ) {
        let startTime = CACurrentMediaTime()
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let config = mode.config
        guard drawableSize.width > 0, drawableSize.height > 0,
              drawable.texture.pixelFormat == config.layerPixelFormat else
        {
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
            mode: mode,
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
            drawableHeight: Int(drawableSize.height),
            uvOriginX: frame.uvOriginX,
            uvOriginY: frame.uvOriginY,
            uvSizeX: frame.uvSizeX,
            uvSizeY: frame.uvSizeY
        )
        encoder.setRenderPipelineState(pipelineState(for: mode))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PictureQuadUniforms>.stride, index: 0)
        encoder.setFragmentTexture(bound.luma, index: 0)
        encoder.setFragmentTexture(bound.chroma, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        cursor.encode(
            encoder: encoder,
            frameWidth: frame.width,
            frameHeight: frame.height,
            fit: uniforms,
            mode: mode
        )
        return (frame, bound)
    }

    private func pipelineState(for mode: PictureSurfaceMode) -> MTLRenderPipelineState {
        switch mode {
        case .sdrNv12: sdrPipeline
        case .hdr10Passthrough: hdr10PqPipeline
        case .hdr10ToneMappedToSdr: hdr10ToSdrPipeline
        }
    }
}

// MARK: - Textures & Aspect-Fit Geometry

extension PictureRenderCore {

    func retainTexturesUntilCompletion(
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
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, lumaFormat, width, height, 0, &lumaRef
        )
        var chromaRef: CVMetalTexture?
        let uvStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, chromaFormat, chromaWidth, chromaHeight, 1, &chromaRef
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
        drawableHeight: Int,
        uvOriginX: Float = 0,
        uvOriginY: Float = 0,
        uvSizeX: Float = 1,
        uvSizeY: Float = 1
    ) -> PictureQuadUniforms {
        guard videoWidth > 0, videoHeight > 0, drawableWidth > 0, drawableHeight > 0 else {
            return PictureQuadUniforms(
                scaleX: 1,
                scaleY: 1,
                uvOriginX: uvOriginX,
                uvOriginY: uvOriginY,
                uvSizeX: uvSizeX,
                uvSizeY: uvSizeY
            )
        }

        let videoAspect = Float(videoWidth) / Float(videoHeight)
        let viewAspect = Float(drawableWidth) / Float(drawableHeight)
        if videoAspect > viewAspect {
            return PictureQuadUniforms(
                scaleX: 1,
                scaleY: viewAspect / videoAspect,
                uvOriginX: uvOriginX,
                uvOriginY: uvOriginY,
                uvSizeX: uvSizeX,
                uvSizeY: uvSizeY
            )
        }
        return PictureQuadUniforms(
            scaleX: videoAspect / viewAspect,
            scaleY: 1,
            uvOriginX: uvOriginX,
            uvOriginY: uvOriginY,
            uvSizeX: uvSizeX,
            uvSizeY: uvSizeY
        )
    }
}

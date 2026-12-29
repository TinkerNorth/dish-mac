// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Inline value-type hardware cursor compositor owned exclusively on
// `ScreenRenderThread` (`ThreadRole.videoRender`): uploads `0x07` custom RGBA
// and cached standard cursor shapes and encodes the SDR or 203-nit PQ HDR
// cursor quad with zero `CAMetalLayer` accesses and zero locks.

import DishCore
import DishEngine
import Metal

/// Inline hardware-cursor upload and Metal quad compositor stored by value
/// inside `PictureRenderCore`.
struct PictureCursorCompositor {
    let sdrPipeline: MTLRenderPipelineState?
    let hdrPipeline: MTLRenderPipelineState?

    var currentCursor: ScreenCursorState?
    var texture: MTLTexture?
    var width = 0
    var height = 0
    var hotspotX = 0
    var hotspotY = 0
    var uploadedGen: UInt16 = 0
    var uploadedStandardShape: ScreenStandardCursorShape?
    var standardCursors = StandardCursorTextureBank()

    init(sdrPipeline: MTLRenderPipelineState?, hdrPipeline: MTLRenderPipelineState?) {
        self.sdrPipeline = sdrPipeline
        self.hdrPipeline = hdrPipeline
    }

    mutating func reset() {
        currentCursor = nil
        texture = nil
        width = 0
        height = 0
        hotspotX = 0
        hotspotY = 0
        uploadedStandardShape = nil
        standardCursors.clear()
    }

    mutating func update(_ cursor: ScreenCursorState, device: MTLDevice) {
        currentCursor = cursor
        if let standard = cursor.standardShape, standard != .custom {
            guard uploadedStandardShape != standard || texture == nil else { return }
            if let entry = standardCursors.texture(for: standard, device: device) {
                texture = entry.texture
                width = entry.width
                height = entry.height
                hotspotX = entry.hotspotX
                hotspotY = entry.hotspotY
                uploadedStandardShape = standard
            }
            return
        }
        guard let bytes = cursor.rgbaBytes,
              cursor.rgbaWidth > 0,
              cursor.rgbaHeight > 0,
              bytes.count == cursor.rgbaWidth * cursor.rgbaHeight * 4 else { return }
        if uploadedStandardShape == nil, cursor.shapeGen == uploadedGen, texture != nil {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: cursor.rgbaWidth,
            height: cursor.rgbaHeight,
            mipmapped: false
        )
        desc.usage = .shaderRead
        guard let uploaded = device.makeTexture(descriptor: desc) else { return }
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            uploaded.replace(
                region: MTLRegionMake2D(0, 0, cursor.rgbaWidth, cursor.rgbaHeight),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: cursor.rgbaWidth * 4
            )
        }
        texture = uploaded
        width = cursor.rgbaWidth
        height = cursor.rgbaHeight
        hotspotX = cursor.hotspotX
        hotspotY = cursor.hotspotY
        uploadedGen = cursor.shapeGen
        uploadedStandardShape = nil
    }

    func encode(
        encoder: MTLRenderCommandEncoder,
        frameWidth: Int,
        frameHeight: Int,
        fit: PictureQuadUniforms,
        mode: PictureSurfaceMode
    ) {
        guard let cursor = currentCursor,
              cursor.visible,
              let cursorTex = texture,
              width > 0,
              height > 0,
              frameWidth > 0,
              frameHeight > 0,
              let pipeline = mode == .hdr10Passthrough ? hdrPipeline : sdrPipeline else
        {
            return
        }
        let normX = Float(cursor.x - hotspotX) / Float(frameWidth)
        let normY = Float(cursor.y - hotspotY) / Float(frameHeight)
        let normW = Float(width) / Float(frameWidth)
        let normH = Float(height) / Float(frameHeight)
        var uniforms = CursorQuadUniforms(
            originNdc: SIMD2<Float>((normX * 2.0 - 1.0) * fit.scaleX, (1.0 - normY * 2.0) * fit.scaleY),
            sizeNdc: SIMD2<Float>(normW * 2.0 * fit.scaleX, normH * 2.0 * fit.scaleY)
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<CursorQuadUniforms>.stride, index: 0)
        encoder.setFragmentTexture(cursorTex, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}

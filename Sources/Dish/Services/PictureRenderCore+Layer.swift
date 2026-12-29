// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Metal
import QuartzCore

// MARK: - Pipelines & CAMetalLayer EDR / HDR10 Configuration (D-103)

extension PictureRenderCore {

    static func makePipeline(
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

    static func makeCursorPipeline(
        device: MTLDevice,
        library: MTLLibrary,
        pixelFormat: MTLPixelFormat,
        fragmentName: String = "cursorFragment"
    ) -> MTLRenderPipelineState? {
        guard let vertexFn = library.makeFunction(name: "cursorVertex"),
              let fragmentFn = library.makeFunction(name: fragmentName) else { return nil }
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

    @MainActor
    static func applyLayerConfig(
        config: PictureSurfaceConfig,
        drawableSize: CGSize,
        contentsScale: CGFloat,
        displaySyncEnabled: Bool,
        hdrMetadata: MoonlightHdrMetadata? = nil,
        to layer: CAMetalLayer
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.pixelFormat = config.layerPixelFormat
        layer.wantsExtendedDynamicRangeContent = config.wantsExtendedDynamicRange
        if config.wantsExtendedDynamicRange {
            layer.edrMetadata = makeEdrMetadata(from: hdrMetadata)
        } else {
            // D-103 Hard Law S-1: zero one-way HDR10 latch on HDR10 -> SDR revert.
            layer.edrMetadata = nil
        }
        if #available(macOS 26.0, *) {
            layer.preferredDynamicRange = config.wantsExtendedDynamicRange ? .high : .standard
        }
        layer.colorspace = CGColorSpace(name: config.colorSpace.cgColorSpaceName)
        layer.displaySyncEnabled = displaySyncEnabled
        if contentsScale > 0, abs(layer.contentsScale - contentsScale) > 0.001 {
            layer.contentsScale = contentsScale
        }
        if drawableSize.width > 0, drawableSize.height > 0, layer.drawableSize != drawableSize {
            layer.drawableSize = drawableSize
        }
        CATransaction.commit()
    }

    /// Builds `CAEDRMetadata` from Moonlight/Satellite ST 2086 + CTA-861.3 mastering metadata
    /// with `opticalOutputScale: 10000.0` (PQ normalized full-scale `1.0 == 10,000 nits`, `APP-EDGE-19`).
    static func makeEdrMetadata(from metadata: MoonlightHdrMetadata?) -> CAEDRMetadata {
        guard let meta = metadata,
              meta.maxDisplayLuminance > 0 || meta.maxContentLightLevel > 0 || meta.redX > 0 else
        {
            return CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000.0, opticalOutputScale: 10000.0)
        }
        var displayBytes = Data(capacity: 24)
        let primaries: [UInt16] = [
            meta.greenX, meta.greenY,
            meta.blueX, meta.blueY,
            meta.redX, meta.redY,
            meta.whitePointX, meta.whitePointY
        ]
        for value in primaries {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { displayBytes.append(contentsOf: $0) }
        }
        var maxLum = (UInt32(meta.maxDisplayLuminance) * 10000).bigEndian
        var minLum = UInt32(meta.minDisplayLuminance).bigEndian
        withUnsafeBytes(of: &maxLum) { displayBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: &minLum) { displayBytes.append(contentsOf: $0) }

        var contentBytes = Data(capacity: 4)
        var maxCll = meta.maxContentLightLevel.bigEndian
        var maxFall = meta.maxFrameAverageLightLevel.bigEndian
        withUnsafeBytes(of: &maxCll) { contentBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: &maxFall) { contentBytes.append(contentsOf: $0) }

        return CAEDRMetadata.hdr10(displayInfo: displayBytes, contentInfo: contentBytes, opticalOutputScale: 10000.0)
    }

    @MainActor
    static func applySurfaceConfig(
        _ config: PictureSurfaceConfig,
        hdrMetadata: MoonlightHdrMetadata? = nil,
        to layer: CAMetalLayer
    ) {
        applyLayerConfig(
            config: config,
            drawableSize: layer.drawableSize,
            contentsScale: layer.contentsScale,
            displaySyncEnabled: layer.displaySyncEnabled,
            hdrMetadata: hdrMetadata,
            to: layer
        )
    }
}

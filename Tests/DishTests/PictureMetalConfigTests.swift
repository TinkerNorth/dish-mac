// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import Metal
import QuartzCore
import XCTest
@testable import Dish

final class PictureMetalConfigTests: XCTestCase {

    func testSurfaceModeSelectsExpectedPixelFormatColorSpaceAndEdr() {
        let sdrOnSdr = PictureSurfaceMode.select(isHdr10Frame: false, displaySupportsEdr: false).config
        XCTAssertEqual(sdrOnSdr.mode, .sdrNv12)
        XCTAssertEqual(sdrOnSdr.layerPixelFormat, .bgra8Unorm)
        XCTAssertEqual(sdrOnSdr.colorSpace, .itur709)
        XCTAssertEqual(sdrOnSdr.colorSpace.cgColorSpaceName, CGColorSpace.itur_709)
        XCTAssertFalse(sdrOnSdr.wantsExtendedDynamicRange)
        XCTAssertEqual(sdrOnSdr.lumaPixelFormat, .r8Unorm)
        XCTAssertEqual(sdrOnSdr.chromaPixelFormat, .rg8Unorm)
        XCTAssertEqual(sdrOnSdr.fragmentFunctionName, "pictureFragmentSdr")

        let sdrOnEdr = PictureSurfaceMode.select(isHdr10Frame: false, displaySupportsEdr: true).config
        XCTAssertEqual(sdrOnEdr.mode, .sdrNv12)
        XCTAssertFalse(sdrOnEdr.wantsExtendedDynamicRange)

        let hdrOnEdr = PictureSurfaceMode.select(isHdr10Frame: true, displaySupportsEdr: true).config
        XCTAssertEqual(hdrOnEdr.mode, .hdr10Passthrough)
        XCTAssertEqual(hdrOnEdr.layerPixelFormat, .bgr10a2Unorm)
        XCTAssertEqual(hdrOnEdr.colorSpace, .itur2100Pq)
        XCTAssertEqual(hdrOnEdr.colorSpace.cgColorSpaceName, CGColorSpace.itur_2100_PQ)
        XCTAssertTrue(hdrOnEdr.wantsExtendedDynamicRange)
        XCTAssertEqual(hdrOnEdr.lumaPixelFormat, .r16Unorm)
        XCTAssertEqual(hdrOnEdr.chromaPixelFormat, .rg16Unorm)
        XCTAssertEqual(hdrOnEdr.fragmentFunctionName, "pictureFragmentHdr10Pq")

        let hdrOnSdr = PictureSurfaceMode.select(isHdr10Frame: true, displaySupportsEdr: false).config
        XCTAssertEqual(hdrOnSdr.mode, .hdr10ToneMappedToSdr)
        XCTAssertEqual(hdrOnSdr.layerPixelFormat, .bgra8Unorm)
        XCTAssertEqual(hdrOnSdr.colorSpace, .itur709)
        XCTAssertEqual(hdrOnSdr.colorSpace.cgColorSpaceName, CGColorSpace.itur_709)
        XCTAssertFalse(hdrOnSdr.wantsExtendedDynamicRange)
        XCTAssertEqual(hdrOnSdr.lumaPixelFormat, .r16Unorm)
        XCTAssertEqual(hdrOnSdr.chromaPixelFormat, .rg16Unorm)
        XCTAssertEqual(hdrOnSdr.fragmentFunctionName, "pictureFragmentHdr10ToSdr")
    }

    func testPictureMetalRendererCompilesSdrHdr10PqAndToneMapPipelines() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("No Metal GPU device available")
        }
        XCTAssertTrue(
            PictureMetalRenderer.verifyPipelinesCompile(),
            "All Metal pipelines (SDR, HDR10 PQ, HDR10->SDR tone map, and hardware cursor) must compile cleanly"
        )
    }

    func testStandardCursorTextureBankRasterizesAndCachesAllStandardShapes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU device available")
        }
        let shapes: [ScreenStandardCursorShape] = [
            .arrow, .ibeam, .hand, .wait, .crosshair,
            .resizeNS, .resizeEW, .resizeNESW, .resizeNWSE, .move, .notAllowed
        ]
        var bank = StandardCursorTextureBank()
        for shape in shapes {
            let raster = try XCTUnwrap(StandardCursorTextureBank.rasterize(shape: shape))
            XCTAssertEqual(raster.width, 32)
            XCTAssertEqual(raster.height, 32)
            XCTAssertEqual(raster.rgba.count, 32 * 32 * 4)
            let nonZeroAlpha = stride(from: 3, to: raster.rgba.count, by: 4).contains { raster.rgba[$0] > 0 }
            XCTAssertTrue(nonZeroAlpha, "Standard cursor \(shape) must contain visible pixels")

            let first = try XCTUnwrap(bank.texture(for: shape, device: device))
            let second = try XCTUnwrap(bank.texture(for: shape, device: device))
            XCTAssertTrue(first.texture === second.texture, "Standard cursor GPU textures must be cached")
        }
        XCTAssertNil(bank.texture(for: .custom, device: device))
    }

    func testHdr10EdrMetadataConstructionAndZeroLatchSdrRevert() {
        let meta = MoonlightHdrMetadata(
            redX: 34000,
            redY: 16000,
            greenX: 13250,
            greenY: 34500,
            blueX: 7500,
            blueY: 3000,
            whitePointX: 15635,
            whitePointY: 16450,
            maxDisplayLuminance: 1000,
            minDisplayLuminance: 1,
            maxContentLightLevel: 800,
            maxFrameAverageLightLevel: 400
        )
        let edr = PictureRenderCore.makeEdrMetadata(from: meta)
        XCTAssertNotNil(edr, "Valid ST 2086 + CTA-861.3 metadata must produce CAEDRMetadata")

        let layer = CAMetalLayer()
        PictureRenderCore.applyLayerConfig(
            config: PictureSurfaceMode.hdr10Passthrough.config,
            drawableSize: CGSize(width: 1920, height: 1080),
            contentsScale: 2.0,
            displaySyncEnabled: true,
            hdrMetadata: meta,
            to: layer
        )
        XCTAssertEqual(layer.pixelFormat, .bgr10a2Unorm)
        XCTAssertTrue(layer.wantsExtendedDynamicRangeContent)
        XCTAssertNotNil(layer.edrMetadata)

        // Switching back to SDR must cleanly clear EDR metadata and PQ colorspace with zero latch (D-103).
        PictureRenderCore.applyLayerConfig(
            config: PictureSurfaceMode.sdrNv12.config,
            drawableSize: CGSize(width: 1920, height: 1080),
            contentsScale: 2.0,
            displaySyncEnabled: true,
            hdrMetadata: nil,
            to: layer
        )
        XCTAssertEqual(layer.pixelFormat, .bgra8Unorm)
        XCTAssertFalse(layer.wantsExtendedDynamicRangeContent)
        XCTAssertNil(layer.edrMetadata)
        XCTAssertEqual(layer.colorspace?.name, CGColorSpace.itur_709)
    }
}

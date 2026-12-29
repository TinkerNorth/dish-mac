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

    @MainActor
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

    func testCleanApertureComputationCropsMacroblockPaddingAccurately() {
        let padded4k = ScreenCleanAperture.compute(
            cleanRect: CGRect(x: 0, y: 0, width: 3840, height: 2160),
            codedWidth: 3840,
            codedHeight: 2176
        )
        XCTAssertEqual(padded4k.visibleWidth, 3840)
        XCTAssertEqual(padded4k.visibleHeight, 2160)
        XCTAssertEqual(padded4k.uvOriginX, 0, accuracy: 0.0001)
        XCTAssertEqual(padded4k.uvOriginY, 0, accuracy: 0.0001)
        XCTAssertEqual(padded4k.uvSizeX, 1, accuracy: 0.0001)
        XCTAssertEqual(padded4k.uvSizeY, Float(2160.0 / 2176.0), accuracy: 0.0001)

        let offset = ScreenCleanAperture.compute(
            cleanRect: CGRect(x: 16, y: 8, width: 1920, height: 1080),
            codedWidth: 1952,
            codedHeight: 1096
        )
        XCTAssertEqual(offset.visibleWidth, 1920)
        XCTAssertEqual(offset.visibleHeight, 1080)
        XCTAssertEqual(offset.uvOriginX, Float(16.0 / 1952.0), accuracy: 0.0001)
        XCTAssertEqual(offset.uvOriginY, Float(8.0 / 1096.0), accuracy: 0.0001)

        let invalid = ScreenCleanAperture.compute(cleanRect: .zero, codedWidth: 1920, codedHeight: 1080)
        XCTAssertEqual(invalid.visibleWidth, 1920)
        XCTAssertEqual(invalid.visibleHeight, 1080)
        XCTAssertEqual(invalid.uvSizeX, 1, accuracy: 0.0001)
        XCTAssertEqual(invalid.uvSizeY, 1, accuracy: 0.0001)
    }

    func testMetalShadersIncludePqCursorAndLockFreeSurfaceMaskRoundTrip() {
        XCTAssertTrue(
            PictureMetalShaders.source.contains("fragment float4 cursorPqFragment("),
            "ERR-WIRE-16 / RES-2: HDR10 PQ pipeline must render cursor via 203-nit PQ fragment shader"
        )
        for mode in [PictureSurfaceMode.sdrNv12, .hdr10Passthrough, .hdr10ToneMappedToSdr] {
            for sync in [false, true] {
                let bits = PictureSurfaceMask.encode(mode: mode, displaySync: sync)
                XCTAssertEqual(PictureSurfaceMask.decodeMode(bits), mode)
                XCTAssertEqual(PictureSurfaceMask.decodeDisplaySync(bits), sync)
            }
        }
        XCTAssertTrue(PictureRenderModePolicy.shouldSkipDraw(desired: .hdr10Passthrough, applied: .sdrNv12))
        XCTAssertFalse(PictureRenderModePolicy.shouldSkipDraw(desired: .hdr10ToneMappedToSdr, applied: .sdrNv12))
        XCTAssertFalse(PictureRenderModePolicy.shouldSkipDraw(desired: .hdr10Passthrough, applied: .hdr10Passthrough))
    }

    @MainActor
    func testPictureRenderControlTracksAppliedStateWithoutLockedBox() {
        let control = PictureRenderControl(initialMode: .sdrNv12, initialDisplaySync: true) { _, _, _, _ in }
        XCTAssertEqual(control.appliedMode, .sdrNv12)
        XCTAssertTrue(control.appliedDisplaySync)
        XCTAssertEqual(control.appliedHdrMetadataGen, -1)

        control.noteApplied(mode: .hdr10Passthrough, displaySync: false, hdrMetadataGen: 7)
        XCTAssertEqual(control.appliedMode, .hdr10Passthrough)
        XCTAssertFalse(control.appliedDisplaySync)
        XCTAssertEqual(control.appliedHdrMetadataGen, 7)
    }
}

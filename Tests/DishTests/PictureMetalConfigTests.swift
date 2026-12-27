// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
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
        let mailbox = ScreenFrameMailbox()
        let renderer = PictureMetalRenderer(mailbox: mailbox)
        XCTAssertNotNil(renderer, "All three Metal pipelines (SDR, HDR10 PQ, HDR10->SDR tone map) must compile cleanly")
    }
}

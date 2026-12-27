// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import Foundation
import XCTest
@testable import Dish

final class AppArtworkCacheTests: XCTestCase {

    private func makeSolidPng(width: Int, height: Int, color: NSColor) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testCacheStoresOnDiskDownsamplesOffMainAndRevalidatesWithIfNoneMatch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppArtworkCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let png = try makeSolidPng(width: 600, height: 900, color: .systemBlue)
        let cache = AppArtworkCache(diskDirectory: tempDir)
        let req1 = AppArtworkRequest(connectionId: "mid:pc1", appId: "hades", variant: .cover, etag: "v1", maxPixelSize: 180)

        let probe = FetchProbe()
        let first = await cache.image(for: req1) { ifNoneMatch in
            XCTAssertNil(ifNoneMatch)
            await probe.record(etag: ifNoneMatch)
            return .image(png, etag: "v1")
        }
        let img1 = try XCTUnwrap(first)
        XCTAssertLessThanOrEqual(max(img1.width, img1.height), 180, "Thumbnail must be Retina-downsampled to maxPixelSize")
        let count1 = await probe.count
        XCTAssertEqual(count1, 1)

        // Memory cache hit: zero network fetch
        let memHit = await cache.image(for: req1) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNotNil(memHit)
        let count2 = await probe.count
        XCTAssertEqual(count2, 1)

        // Fresh cache instance over same disk dir: ETag matches -> zero network fetch
        let coldCache = AppArtworkCache(diskDirectory: tempDir)
        let diskHit = await coldCache.image(for: req1) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNotNil(diskHit)
        let count3 = await probe.count
        XCTAssertEqual(count3, 1)

        // Updated ETag in request triggers If-None-Match revalidation; 304 serves cached bytes cleanly
        let req2 = AppArtworkRequest(connectionId: "mid:pc1", appId: "hades", variant: .cover, etag: "v2", maxPixelSize: 180)
        let revalidated = await coldCache.image(for: req2) { ifNoneMatch in
            await probe.record(etag: ifNoneMatch)
            return .notModified
        }
        XCTAssertNotNil(revalidated)
        let lastEtag = await probe.lastEtag
        let count4 = await probe.count
        XCTAssertEqual(lastEtag, "v1")
        XCTAssertEqual(count4, 2)
    }

    func testDiskStemIsDeterministicAndTraversalSafe() {
        let stem = AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .cover)
        XCTAssertEqual(stem.count, 32)
        XCTAssertFalse(stem.contains("/"))
        XCTAssertFalse(stem.contains("."))
        XCTAssertEqual(stem, AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .cover))
        XCTAssertNotEqual(stem, AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .hero))
    }
}

private actor FetchProbe {
    var count = 0
    var lastEtag: String?

    func record(etag: String?) {
        count += 1
        lastEtag = etag
    }
}

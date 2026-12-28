// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import Foundation
import os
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
        let tempDir = makeTempDir()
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
        XCTAssertLessThanOrEqual(max(img1.width, img1.height), 180)
        let count1 = await probe.count
        XCTAssertEqual(count1, 1)

        let memHit = await cache.image(for: req1) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNotNil(memHit)
        let count2 = await probe.count
        XCTAssertEqual(count2, 1)

        let coldCache = AppArtworkCache(diskDirectory: tempDir)
        let diskHit = await coldCache.image(for: req1) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNotNil(diskHit)
        let count3 = await probe.count
        XCTAssertEqual(count3, 1)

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

    func testDiskStemUsesSha256AndIsDeterministicAndTraversalSafe() {
        let stem = AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .cover)
        XCTAssertEqual(stem.count, 64)
        XCTAssertTrue(stem.allSatisfy(\.isHexDigit))
        XCTAssertFalse(stem.contains("/"))
        XCTAssertFalse(stem.contains("."))
        XCTAssertEqual(stem, AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .cover))
        XCTAssertNotEqual(stem, AppArtworkCache.diskStem(connectionId: "../etc/passwd", appId: "../../secret", variant: .hero))
    }

    func testMagicByteValidationRejectsTamperedNonImageFilesOnDiskAndDecode() async throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let svgPayload = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"10\" height=\"10\"/></svg>".utf8)
        XCTAssertNil(AppArtworkCache.decodeThumbnail(data: svgPayload, maxPixelSize: 180))

        let stem = AppArtworkCache.diskStem(connectionId: "mid:pc1", appId: "tampered", variant: .cover)
        try svgPayload.write(to: tempDir.appendingPathComponent("\(stem).img"))
        try "v1".write(to: tempDir.appendingPathComponent("\(stem).etag"), atomically: true, encoding: .utf8)

        let cache = AppArtworkCache(diskDirectory: tempDir)
        let probe = FetchProbe()
        let req = AppArtworkRequest(connectionId: "mid:pc1", appId: "tampered", variant: .cover, etag: "v1", maxPixelSize: 180)
        let result = await cache.image(for: req) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNil(result, "Tampered non-image file on disk must be rejected before ImageIO")
        let fetchCount = await probe.count
        XCTAssertEqual(fetchCount, 1, "Invalid disk file must not count as a cache hit")
    }

    func testInFlightDeduplicationCoalescesConcurrentRequestsAcrossDifferentSizes() async throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let png = try makeSolidPng(width: 600, height: 900, color: .systemGreen)
        let cache = AppArtworkCache(diskDirectory: tempDir)
        let probe = FetchProbe()
        let gate = AsyncBarrier()

        let smallReq = AppArtworkRequest(connectionId: "mid:pc1", appId: "celeste", variant: .cover, etag: "v1", maxPixelSize: 160)
        let largeReq = AppArtworkRequest(connectionId: "mid:pc1", appId: "celeste", variant: .cover, etag: "v1", maxPixelSize: 440)

        async let smallImg = cache.image(for: smallReq) { etag in
            await probe.record(etag: etag)
            await gate.wait()
            return .image(png, etag: "v1")
        }
        async let largeImg = cache.image(for: largeReq) { etag in
            await probe.record(etag: etag)
            await gate.wait()
            return .image(png, etag: "v1")
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        await gate.release()

        let smallResult = await smallImg
        let largeResult = await largeImg
        let small = try XCTUnwrap(smallResult)
        let large = try XCTUnwrap(largeResult)
        let fetchCount = await probe.count
        XCTAssertEqual(fetchCount, 1, "Simultaneous multi-size requests for the same asset must share ONE download")
        XCTAssertLessThanOrEqual(max(small.width, small.height), 160)
        XCTAssertLessThanOrEqual(max(large.width, large.height), 440)
        XCTAssertGreaterThan(max(large.width, large.height), max(small.width, small.height))
    }

    func testNilEtagRemovesStaleDiskEtagAndExpiresAfterTtl() async throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let png = try makeSolidPng(width: 400, height: 600, color: .systemOrange)
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = AppArtworkCache(diskDirectory: tempDir, nilEtagTtl: 60, now: { clock.withLock { $0 } })
        let stem = AppArtworkCache.diskStem(connectionId: "moonlight:1", appId: "42", variant: .cover)
        let etagUrl = tempDir.appendingPathComponent("\(stem).etag")

        let withEtag = AppArtworkRequest(connectionId: "moonlight:1", appId: "42", variant: .cover, etag: "old-v1", maxPixelSize: 180)
        let seeded = await cache.image(for: withEtag) { _ in .image(png, etag: "old-v1") }
        XCTAssertNotNil(seeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: etagUrl.path))

        clock.withLock { $0 = $0.addingTimeInterval(120) }
        let probe = FetchProbe()
        let nilEtagReq = AppArtworkRequest(connectionId: "moonlight:1", appId: "42", variant: .cover, etag: nil, maxPixelSize: 180)
        let fetchedNil = await cache.image(for: nilEtagReq) { etag in
            await probe.record(etag: etag)
            return .image(png, etag: nil)
        }
        XCTAssertNotNil(fetchedNil)
        let countAfterNil = await probe.count
        XCTAssertEqual(countAfterNil, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: etagUrl.path), "Writing a nil-ETag entry must delete stale .etag")

        clock.withLock { $0 = $0.addingTimeInterval(30) }
        let withinTtl = await cache.image(for: nilEtagReq) { etag in
            await probe.record(etag: etag)
            return .unavailable
        }
        XCTAssertNotNil(withinTtl)
        let countWithinTtl = await probe.count
        XCTAssertEqual(countWithinTtl, 1)

        clock.withLock { $0 = $0.addingTimeInterval(40) }
        let pastTtl = await cache.image(for: nilEtagReq) { etag in
            await probe.record(etag: etag)
            return .image(png, etag: nil)
        }
        XCTAssertNotNil(pastTtl)
        let countPastTtl = await probe.count
        XCTAssertEqual(countPastTtl, 2)
    }

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AppArtworkCacheTests-\(UUID().uuidString)", isDirectory: true)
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

private actor AsyncBarrier {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

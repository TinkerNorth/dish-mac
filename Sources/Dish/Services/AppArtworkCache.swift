// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Dedicated Swift actor `AppArtworkCache` (D-104): bounded `NSCache<NSString, CGImage>`
// + `Caches/AppArt/` ETag disk cache + `If-None-Match` revalidation + off-main
// `CGImageSourceCreateThumbnailAtIndex` Retina downsampling for Satellite `/art`
// and Moonlight `/appasset` box art.

import AppKit
import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Immutable request identifying one artwork asset at a target Retina pixel size.
struct AppArtworkRequest: Hashable, Sendable {
    let connectionId: String
    let appId: String
    let variant: ScreenAppArtVariant
    let etag: String?
    let maxPixelSize: Int

    init(
        connectionId: String,
        appId: String,
        variant: ScreenAppArtVariant = .cover,
        etag: String? = nil,
        maxPixelSize: Int = 360
    ) {
        self.connectionId = connectionId
        self.appId = appId
        self.variant = variant
        self.etag = etag
        self.maxPixelSize = max(64, maxPixelSize)
    }
}

/// Pure view-layer environment seam for per-tile off-main artwork loading (ViewPurity V2/V6).
struct AppArtworkLoader: Sendable {
    let load: @Sendable (AppArtworkRequest) async -> CGImage?

    static let noop = AppArtworkLoader { _ in nil }
}

extension EnvironmentValues {
    @Entry var appArtworkLoader = AppArtworkLoader.noop
}

/// Dedicated actor managing authenticated LAN game artwork with in-memory `NSCache`,
/// `Caches/AppArt/` ETag disk persistence, request deduplication, and off-main
/// `CGImageSourceCreateThumbnailAtIndex` Retina downsampling (zero `@MainActor` decode).
actor AppArtworkCache {

    static let defaultMaxMemoryBytes = 64 * 1024 * 1024
    static let defaultMaxMemoryCount = 240
    static let defaultMaxDiskBytes = 128 * 1024 * 1024

    private let memoryCache: NSCache<NSString, CGImage>
    private let diskDirectory: URL
    private let maxDiskBytes: Int
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private var diskDirectoryCreated = false

    init(
        diskDirectory: URL? = nil,
        maxMemoryBytes: Int = defaultMaxMemoryBytes,
        maxMemoryCount: Int = defaultMaxMemoryCount,
        maxDiskBytes: Int = defaultMaxDiskBytes
    ) {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = maxMemoryBytes
        cache.countLimit = maxMemoryCount
        memoryCache = cache
        self.maxDiskBytes = maxDiskBytes
        if let diskDirectory {
            self.diskDirectory = diskDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.diskDirectory = caches.appendingPathComponent("AppArt", isDirectory: true)
        }
    }

    /// Loads or fetches a Retina-downsampled `CGImage` for `request`, caching by
    /// `(connectionId, appId, variant, etag)` across memory and `Caches/AppArt/`.
    func image(
        for request: AppArtworkRequest,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtFetchResult
    ) async -> CGImage? {
        let memKey = Self.memoryKey(for: request)
        if let hit = memoryCache.object(forKey: memKey as NSString) {
            return hit
        }

        let stem = Self.diskStem(connectionId: request.connectionId, appId: request.appId, variant: request.variant)
        let cachedEtag = readDiskEtag(stem: stem)
        if let diskBytes = readDiskBytes(stem: stem) {
            let etagMatches = request.etag == nil || (cachedEtag != nil && cachedEtag == request.etag)
            if etagMatches, let decoded = Self.decodeThumbnail(data: diskBytes, maxPixelSize: request.maxPixelSize) {
                storeInMemory(decoded, forKey: memKey)
                return decoded
            }
        }

        if let existing = inFlight[memKey] {
            return await existing.value
        }

        let task = Task<CGImage?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await fetch(cachedEtag)
            return await finishFetch(
                result: result,
                request: request,
                memKey: memKey,
                stem: stem
            )
        }
        inFlight[memKey] = task
        let resolved = await task.value
        inFlight.removeValue(forKey: memKey)
        return resolved
    }

    /// Clears in-memory cache entries (disk cache remains available for fast relaunch).
    func clearMemory() {
        memoryCache.removeAllObjects()
    }

    /// Off-main Retina downsampling using ImageIO (`CGImageSourceCreateThumbnailAtIndex`).
    static func decodeThumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, data.count <= AppArtValidation.maxBytes else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    /// Deterministic traversal-safe 128-bit hex filename stem for `(connectionId, appId, variant)`.
    static func diskStem(connectionId: String, appId: String, variant: ScreenAppArtVariant) -> String {
        let input = "\(connectionId)\u{0}\(appId)\u{0}\(variant.rawValue)"
        let hi = fnv1a64(input, seed: 0xCBF2_9CE4_8422_2325)
        let lo = fnv1a64(String(input.reversed()), seed: 0x8422_2325_CBF2_9CE4)
        return String(format: "%016llx%016llx", locale: Locale(identifier: "en_US_POSIX"), hi, lo)
    }

    private func finishFetch(
        result: AppArtFetchResult,
        request: AppArtworkRequest,
        memKey: String,
        stem: String
    ) -> CGImage? {
        switch result {
        case let .image(data, responseEtag):
            let effectiveEtag = responseEtag ?? request.etag
            writeDisk(data: data, etag: effectiveEtag, stem: stem)
            guard let decoded = Self.decodeThumbnail(data: data, maxPixelSize: request.maxPixelSize) else {
                return nil
            }
            storeInMemory(decoded, forKey: memKey)
            return decoded
        case .notModified:
            guard let diskBytes = readDiskBytes(stem: stem),
                  let decoded = Self.decodeThumbnail(data: diskBytes, maxPixelSize: request.maxPixelSize) else
            {
                return nil
            }
            if let reqEtag = request.etag {
                writeDiskEtag(reqEtag, stem: stem)
            }
            storeInMemory(decoded, forKey: memKey)
            return decoded
        case .unavailable:
            guard let diskBytes = readDiskBytes(stem: stem),
                  let decoded = Self.decodeThumbnail(data: diskBytes, maxPixelSize: request.maxPixelSize) else
            {
                return nil
            }
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }
    }

    private func storeInMemory(_ image: CGImage, forKey key: String) {
        let cost = max(1, image.bytesPerRow * image.height)
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    private static func memoryKey(for request: AppArtworkRequest) -> String {
        "\(request.connectionId)::\(request.appId)::\(request.variant.rawValue)::\(request.etag ?? "")::\(request.maxPixelSize)"
    }

    private static func fnv1a64(_ text: String, seed: UInt64) -> UInt64 {
        var hash = seed
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return hash
    }

    // MARK: - Disk storage (`Caches/AppArt/`)

    private func ensureDiskDirectory() {
        guard !diskDirectoryCreated else { return }
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        diskDirectoryCreated = true
    }

    private func imageURL(stem: String) -> URL {
        diskDirectory.appendingPathComponent("\(stem).img", isDirectory: false)
    }

    private func etagURL(stem: String) -> URL {
        diskDirectory.appendingPathComponent("\(stem).etag", isDirectory: false)
    }

    private func readDiskBytes(stem: String) -> Data? {
        let url = imageURL(stem: stem)
        guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= AppArtValidation.maxBytes else {
            return nil
        }
        return data
    }

    private func readDiskEtag(stem: String) -> String? {
        guard let raw = try? String(contentsOf: etagURL(stem: stem), encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func writeDisk(data: Data, etag: String?, stem: String) {
        guard !data.isEmpty, data.count <= AppArtValidation.maxBytes else { return }
        ensureDiskDirectory()
        try? data.write(to: imageURL(stem: stem), options: .atomic)
        if let etag, !etag.isEmpty {
            writeDiskEtag(etag, stem: stem)
        }
        pruneDiskIfNeeded()
    }

    private func writeDiskEtag(_ etag: String, stem: String) {
        ensureDiskDirectory()
        try? etag.write(to: etagURL(stem: stem), atomically: true, encoding: .utf8)
    }

    private func pruneDiskIfNeeded() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var total = 0
        var files: [(url: URL, size: Int, modified: Date)] = []
        for url in entries where url.pathExtension == "img" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            total += size
            files.append((url, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > maxDiskBytes else { return }
        let sorted = files.sorted { $0.modified < $1.modified }
        var remaining = total
        for entry in sorted where remaining > maxDiskBytes {
            try? fm.removeItem(at: entry.url)
            let stem = entry.url.deletingPathExtension().lastPathComponent
            try? fm.removeItem(at: etagURL(stem: stem))
            remaining -= entry.size
        }
    }
}

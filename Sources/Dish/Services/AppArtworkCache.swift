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
/// `Caches/AppArt/` ETag disk persistence, source-level request deduplication,
/// bounded nil-ETag TTL, strict image magic-byte validation, and off-main
/// `CGImageSourceCreateThumbnailAtIndex` Retina downsampling (zero `@MainActor` decode).
actor AppArtworkCache {

    static let defaultMaxMemoryBytes = 64 * 1024 * 1024
    static let defaultMaxMemoryCount = 240
    static let defaultMaxDiskBytes = 128 * 1024 * 1024
    static let defaultNilEtagTtl: TimeInterval = 24 * 60 * 60

    private struct InFlightFetch {
        let id: UUID
        let task: Task<Data?, Never>
    }

    private let memoryCache: NSCache<NSString, CGImage>
    private let diskDirectory: URL
    private let maxDiskBytes: Int
    private let nilEtagTtl: TimeInterval
    private let now: @Sendable () -> Date
    private var inFlight: [String: InFlightFetch] = [:]
    private var nilEtagMemoryExpiry: [String: Date] = [:]
    private var estimatedDiskBytes: Int?
    private var diskDirectoryCreated = false

    /// The one in this user's Caches.
    static func live() -> AppArtworkCache {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return AppArtworkCache(diskDirectory: caches.appendingPathComponent("AppArt", isDirectory: true))
    }

    init(
        diskDirectory: URL,
        maxMemoryBytes: Int = defaultMaxMemoryBytes,
        maxMemoryCount: Int = defaultMaxMemoryCount,
        maxDiskBytes: Int = defaultMaxDiskBytes,
        nilEtagTtl: TimeInterval = defaultNilEtagTtl,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = maxMemoryBytes
        cache.countLimit = maxMemoryCount
        memoryCache = cache
        self.maxDiskBytes = maxDiskBytes
        self.nilEtagTtl = max(0, nilEtagTtl)
        self.now = now
        self.diskDirectory = diskDirectory
    }

    /// Loads or fetches a Retina-downsampled `CGImage` for `request`, deduplicating
    /// network downloads by source key `(connectionId, appId, variant)` across all sizes.
    func image(
        for request: AppArtworkRequest,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtFetchResult
    ) async -> CGImage? {
        let memKey = Self.memoryKey(for: request)
        if let hit = cachedMemoryImage(forKey: memKey, hasEtag: request.etag != nil) {
            return hit
        }

        let stem = Self.diskStem(connectionId: request.connectionId, appId: request.appId, variant: request.variant)
        let cachedEtag = readDiskEtag(stem: stem)
        if let disk = readDiskEntry(stem: stem),
           isFreshDiskEntry(modified: disk.modified, cachedEtag: cachedEtag, requestEtag: request.etag),
           let decoded = Self.decodeThumbnail(data: disk.data, maxPixelSize: request.maxPixelSize)
        {
            storeInMemory(decoded, forKey: memKey, hasEtag: request.etag != nil)
            return decoded
        }

        let rawBytes = await fetchSourceBytes(stem: stem, cachedEtag: cachedEtag, requestEtag: request.etag, fetch: fetch)
        guard let rawBytes,
              let decoded = Self.decodeThumbnail(data: rawBytes, maxPixelSize: request.maxPixelSize) else
        {
            return nil
        }
        storeInMemory(decoded, forKey: memKey, hasEtag: request.etag != nil)
        return decoded
    }

    /// Clears in-memory cache entries (disk cache remains available for fast relaunch).
    func clearMemory() {
        memoryCache.removeAllObjects()
        nilEtagMemoryExpiry.removeAll()
    }

    /// Removes every cached disk and memory artwork entry belonging to a forgotten PC (D-104).
    func evictHost(connectionId: String) {
        let prefix = AppArtValidation.hostHexPrefix(connectionId: connectionId)
        memoryCache.removeAllObjects()
        nilEtagMemoryExpiry = nilEtagMemoryExpiry.filter { !$0.key.hasPrefix("\(connectionId)::") }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: nil) {
            for url in entries where url.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: url)
            }
        }
        estimatedDiskBytes = nil
    }

    /// Off-main Retina downsampling using ImageIO (`CGImageSourceCreateThumbnailAtIndex`).
    static func decodeThumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty,
              data.count <= AppArtValidation.maxBytes,
              AppArtValidation.hasRecognizedImageMagic(data) else
        {
            return nil
        }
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

    /// Deterministic traversal-safe SHA-256 lowercase hex filename stem for `(connectionId, appId, variant)`.
    static func diskStem(connectionId: String, appId: String, variant: ScreenAppArtVariant) -> String {
        AppArtValidation.sha256DiskStem(connectionId: connectionId, appId: appId, variant: variant)
    }

    private func fetchSourceBytes(
        stem: String,
        cachedEtag: String?,
        requestEtag: String?,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtFetchResult
    ) async -> Data? {
        if let existing = inFlight[stem] {
            return await existing.task.value
        }
        let fetchId = UUID()
        let task = Task<Data?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await fetch(cachedEtag)
            return await finishFetchBytes(result: result, requestEtag: requestEtag, stem: stem)
        }
        inFlight[stem] = InFlightFetch(id: fetchId, task: task)
        let bytes = await task.value
        if inFlight[stem]?.id == fetchId {
            inFlight.removeValue(forKey: stem)
        }
        return bytes
    }

    private func finishFetchBytes(
        result: AppArtFetchResult,
        requestEtag: String?,
        stem: String
    ) -> Data? {
        switch result {
        case let .image(data, responseEtag):
            guard !data.isEmpty,
                  data.count <= AppArtValidation.maxBytes,
                  AppArtValidation.hasRecognizedImageMagic(data) else
            {
                return nil
            }
            let effectiveEtag = responseEtag ?? requestEtag
            writeDisk(data: data, etag: effectiveEtag, stem: stem)
            return data
        case .notModified:
            guard let diskBytes = readDiskBytes(stem: stem) else { return nil }
            touchDiskEntry(stem: stem)
            if let requestEtag, !requestEtag.isEmpty {
                writeDiskEtag(requestEtag, stem: stem)
            }
            return diskBytes
        case .unavailable:
            return readDiskBytes(stem: stem)
        }
    }

    private func cachedMemoryImage(forKey key: String, hasEtag: Bool) -> CGImage? {
        if !hasEtag, let expiry = nilEtagMemoryExpiry[key], now() >= expiry {
            memoryCache.removeObject(forKey: key as NSString)
            nilEtagMemoryExpiry.removeValue(forKey: key)
            return nil
        }
        return memoryCache.object(forKey: key as NSString)
    }

    private func storeInMemory(_ image: CGImage, forKey key: String, hasEtag: Bool) {
        let cost = max(1, image.bytesPerRow * image.height)
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
        if !hasEtag {
            nilEtagMemoryExpiry[key] = now().addingTimeInterval(nilEtagTtl)
        }
    }

    private func isFreshDiskEntry(modified: Date?, cachedEtag: String?, requestEtag: String?) -> Bool {
        if let requestEtag {
            return cachedEtag != nil && cachedEtag == requestEtag
        }
        guard let modified else { return false }
        return now().timeIntervalSince(modified) < nilEtagTtl
    }

    private static func memoryKey(for request: AppArtworkRequest) -> String {
        "\(request.connectionId)::\(request.appId)::\(request.variant.rawValue)::\(request.etag ?? "")::\(request.maxPixelSize)"
    }
}

// MARK: - Disk storage (`Caches/AppArt/`)

private extension AppArtworkCache {
    func ensureDiskDirectory() {
        guard !diskDirectoryCreated else { return }
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        diskDirectoryCreated = true
    }

    func imageURL(stem: String) -> URL {
        diskDirectory.appendingPathComponent("\(stem).img", isDirectory: false)
    }

    func etagURL(stem: String) -> URL {
        diskDirectory.appendingPathComponent("\(stem).etag", isDirectory: false)
    }

    func readDiskBytes(stem: String) -> Data? {
        readDiskEntry(stem: stem)?.data
    }

    func readDiskEntry(stem: String) -> (data: Data, modified: Date?)? {
        let url = imageURL(stem: stem)
        guard let data = try? Data(contentsOf: url),
              !data.isEmpty,
              data.count <= AppArtValidation.maxBytes,
              AppArtValidation.hasRecognizedImageMagic(data) else
        {
            return nil
        }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return (data, values?.contentModificationDate)
    }

    func readDiskEtag(stem: String) -> String? {
        guard let raw = try? String(contentsOf: etagURL(stem: stem), encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func writeDisk(data: Data, etag: String?, stem: String) {
        guard !data.isEmpty,
              data.count <= AppArtValidation.maxBytes,
              AppArtValidation.hasRecognizedImageMagic(data) else
        {
            return
        }
        ensureDiskDirectory()
        let imgUrl = imageURL(stem: stem)
        let previousSize = (try? imgUrl.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        try? data.write(to: imgUrl, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: imgUrl.path)
        if let etag, !etag.isEmpty {
            writeDiskEtag(etag, stem: stem)
        } else {
            try? FileManager.default.removeItem(at: etagURL(stem: stem))
        }
        recordDiskWriteAndPruneIfNeeded(deltaBytes: data.count - previousSize)
    }

    func touchDiskEntry(stem: String) {
        let imgUrl = imageURL(stem: stem)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: imgUrl.path)
    }

    func writeDiskEtag(_ etag: String, stem: String) {
        ensureDiskDirectory()
        try? etag.write(to: etagURL(stem: stem), atomically: true, encoding: .utf8)
    }

    func recordDiskWriteAndPruneIfNeeded(deltaBytes: Int) {
        if let current = estimatedDiskBytes {
            let next = max(0, current + deltaBytes)
            estimatedDiskBytes = next
            guard next > maxDiskBytes else { return }
        }
        pruneDiskIfNeeded()
    }

    func pruneDiskIfNeeded() {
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
        guard total > maxDiskBytes else {
            estimatedDiskBytes = total
            return
        }
        let sorted = files.sorted { $0.modified < $1.modified }
        var remaining = total
        for entry in sorted where remaining > maxDiskBytes {
            try? fm.removeItem(at: entry.url)
            let stem = entry.url.deletingPathExtension().lastPathComponent
            try? fm.removeItem(at: etagURL(stem: stem))
            remaining -= entry.size
        }
        estimatedDiskBytes = max(0, remaining)
    }
}

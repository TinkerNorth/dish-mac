// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lock-free atomic surface-mode coordination between `@MainActor` and
// `ScreenRenderThread` (`ThreadRole.videoRender`): zero `TrackedLock`, zero
// `@unchecked Sendable`, and zero `CAMetalLayer` reads or mutations off-main
// (`ERR-WIRE-16`).

import DishCore
import DishEngine
import Foundation

/// Compact atomic bitmask encoding of `PictureSurfaceMode` + `displaySyncEnabled`.
enum PictureSurfaceMask {
    static func encode(mode: PictureSurfaceMode, displaySync: Bool) -> Int64 {
        let modeBits: Int64 = switch mode {
        case .sdrNv12: 0
        case .hdr10Passthrough: 1
        case .hdr10ToneMappedToSdr: 2
        }
        return modeBits | (displaySync ? (1 << 4) : 0)
    }

    static func decodeMode(_ bits: Int64) -> PictureSurfaceMode {
        switch bits & 0xF {
        case 1: .hdr10Passthrough
        case 2: .hdr10ToneMappedToSdr
        default: .sdrNv12
        }
    }

    static func decodeDisplaySync(_ bits: Int64) -> Bool {
        (bits & (1 << 4)) != 0
    }
}

/// Pure render-thread compatibility rule preventing Metal draws with mismatched
/// drawable pixel formats while `@MainActor` applies a requested layer switch.
enum PictureRenderModePolicy {
    static func shouldSkipDraw(
        desired: PictureSurfaceMode,
        applied: PictureSurfaceMode
    ) -> Bool {
        desired.config.layerPixelFormat != applied.config.layerPixelFormat
    }
}

/// Lock-free atomic bridge coordinating `CAMetalLayer` configuration on
/// `@MainActor` with `ScreenRenderThread` without locks or `@unchecked Sendable`.
final class PictureRenderControl: Sendable {
    typealias LayerSyncHandler = @MainActor @Sendable (PictureSurfaceMode, Bool, MoonlightHdrMetadata?, Int64) -> Void

    private let appliedMaskWord: AtomicWord
    private let requestedMaskWord: AtomicWord
    private let appliedHdrGenWord: AtomicWord
    private let requestedHdrGenWord: AtomicWord
    private let onRequestLayerSync: LayerSyncHandler

    init(
        initialMode: PictureSurfaceMode,
        initialDisplaySync: Bool,
        onRequestLayerSync: @escaping LayerSyncHandler
    ) {
        let initialMask = PictureSurfaceMask.encode(mode: initialMode, displaySync: initialDisplaySync)
        appliedMaskWord = AtomicWord.allocatePadded(initialMask)
        requestedMaskWord = AtomicWord.allocatePadded(initialMask)
        appliedHdrGenWord = AtomicWord.allocatePadded(-1)
        requestedHdrGenWord = AtomicWord.allocatePadded(-1)
        self.onRequestLayerSync = onRequestLayerSync
    }

    deinit {
        appliedMaskWord.deallocatePadded()
        requestedMaskWord.deallocatePadded()
        appliedHdrGenWord.deallocatePadded()
        requestedHdrGenWord.deallocatePadded()
    }

    var appliedMode: PictureSurfaceMode {
        PictureSurfaceMask.decodeMode(appliedMaskWord.load())
    }

    var appliedDisplaySync: Bool {
        PictureSurfaceMask.decodeDisplaySync(appliedMaskWord.load())
    }

    var appliedHdrMetadataGen: Int64 {
        appliedHdrGenWord.load()
    }

    /// Called strictly on `@MainActor` immediately after `CAMetalLayer` is updated.
    @MainActor
    func noteApplied(mode: PictureSurfaceMode, displaySync: Bool, hdrMetadataGen: Int64) {
        let mask = PictureSurfaceMask.encode(mode: mode, displaySync: displaySync)
        appliedMaskWord.store(mask)
        requestedMaskWord.store(mask)
        appliedHdrGenWord.store(hdrMetadataGen)
        requestedHdrGenWord.store(hdrMetadataGen)
    }

    /// Called on `ScreenRenderThread`: deduplicates layer-config requests atomically
    /// and hops to `@MainActor` ONLY when desired mode/sync/HDR metadata actually changes.
    func requestSyncIfNeeded(
        desiredMode: PictureSurfaceMode,
        desiredDisplaySync: Bool,
        hdrMetadata: MoonlightHdrMetadata?,
        hdrMetadataGen: Int64
    ) {
        let desiredMask = PictureSurfaceMask.encode(mode: desiredMode, displaySync: desiredDisplaySync)
        let targetHdrGen = desiredMode == .hdr10Passthrough ? hdrMetadataGen : -1
        let prevMask = requestedMaskWord.exchange(desiredMask)
        let prevHdrGen = requestedHdrGenWord.exchange(targetHdrGen)
        guard prevMask != desiredMask || prevHdrGen != targetHdrGen else { return }
        let handler = onRequestLayerSync
        let meta = desiredMode == .hdr10Passthrough ? hdrMetadata : nil
        Task { @MainActor in
            handler(desiredMode, desiredDisplaySync, meta, targetHdrGen)
        }
    }
}

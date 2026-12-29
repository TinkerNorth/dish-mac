// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Tri-state live track reconfiguration payloads posted lock-free from
// `@MainActor` to `ScreenMediaSession`'s `ThreadRole.mediaReceive` thread.

import DishCore

/// Tri-state video track update so audio-only `PATCH` replies never retire an
/// active video decoder and partial v8 `stream` replies preserve existing
/// `chroma` (4:4:4) and HDR10 transfer/color-space fields (`B-09b`).
enum MediaVideoTrackUpdate: Equatable, Sendable {
    /// Leave the active video decoder, chroma, HDR, and dimensions completely untouched.
    case unchanged
    /// Merge partial v8 `MultiStreamEntryDto` video fields onto the current spec.
    case merge(
        codec: ScreenVideoCodec?,
        width: Int,
        height: Int,
        fps: Int,
        chroma: ScreenChromaSubsampling?
    )
    /// Explicitly replace the video track spec (`nil` tears down video).
    case replace(ScreenVideoStreamSpec?)
}

/// Desired live track configuration posted from `@MainActor` to `ThreadRole.mediaReceive`.
final class MediaTrackConfig: Sendable {
    let videoUpdate: MediaVideoTrackUpdate
    let audioEnabled: Bool
    let audioChannels: Int
    let captureStrategy: ScreenCaptureStrategy?

    init(
        videoUpdate: MediaVideoTrackUpdate,
        audioEnabled: Bool,
        audioChannels: Int = ScreenMediaConstants.audioChannels,
        captureStrategy: ScreenCaptureStrategy? = nil
    ) {
        self.videoUpdate = videoUpdate
        self.audioEnabled = audioEnabled
        self.audioChannels = (audioChannels == 6 || audioChannels == 8) ? audioChannels : ScreenMediaConstants.audioChannels
        self.captureStrategy = captureStrategy
    }

    /// Merges partial v8 `PATCH` video fields onto `existing` without clobbering
    /// `chroma` (4:4:4), `hdr`, `bitDepth`, `colorSpace`, or `displayMode` (`B-09b`).
    static func mergeVideoSpec(
        existing: ScreenVideoStreamSpec?,
        codec: ScreenVideoCodec?,
        width: Int,
        height: Int,
        fps: Int,
        chroma: ScreenChromaSubsampling? = nil
    ) -> ScreenVideoStreamSpec {
        var next = existing ?? ScreenVideoStreamSpec(
            codec: codec ?? .hevc,
            chroma: chroma ?? .yuv420,
            width: width,
            height: height,
            fps: max(30, fps)
        )
        if let codec {
            next.codec = codec
        }
        if let chroma {
            next.chroma = chroma
        }
        if width > 0 {
            next.width = width
        }
        if height > 0 {
            next.height = height
        }
        if fps > 0 {
            next.fps = max(30, fps)
        }
        return next
    }
}

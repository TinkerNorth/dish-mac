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
}

extension ScreenMediaSession {

    /// Audio-only live reconfiguration (`PATCH` with `stream: nil` or live `setAudioRouteV8`):
    /// updates audio enablement and channel target without ever touching `videoDecoder` (`B-09b`).
    func updateAudioTrack(enabled: Bool, channels: Int) {
        trackConfigMailbox.post(MediaTrackConfig(
            videoUpdate: .unchanged,
            audioEnabled: enabled,
            audioChannels: channels
        ))
        socket.wake()
    }

    /// Protocol 8 `PATCH /api/screen/streams/:id` live reconfiguration: preserves live
    /// `videoDecoder` when `video == nil` and preserves existing `chroma`/HDR10 fields when
    /// merging partial `MultiStreamEntryDto` updates (`B-09b`).
    func updateMultiStreamTracks(
        video: MultiStreamEntryDto?,
        requestedChroma: ScreenChromaSubsampling? = nil,
        audioEnabled: Bool,
        audioChannels: Int
    ) {
        let videoUpdate: MediaVideoTrackUpdate = if let video, video.width > 0 || video.height > 0 || video.fps > 0 {
            .merge(
                codec: video.codec.flatMap(ScreenVideoCodec.init(rawValue:)),
                width: video.width,
                height: video.height,
                fps: max(30, video.fps),
                chroma: requestedChroma
            )
        } else {
            .unchanged
        }
        trackConfigMailbox.post(MediaTrackConfig(
            videoUpdate: videoUpdate,
            audioEnabled: audioEnabled,
            audioChannels: audioChannels
        ))
        socket.wake()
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

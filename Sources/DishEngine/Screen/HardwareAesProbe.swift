// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Runtime CPU AES-instruction probe, VideoToolbox codec capability inventory,
// and viewer descriptor builder for protocol 6 `POST /api/screen`.

import CoreMedia
import Darwin
import DishCore
import Foundation
import VideoToolbox

/// Runtime probes describing this Mac as a protocol-6 screen viewer.
package enum ScreenViewerProbe {

    /// True when the CPU exposes hardware AES instructions (`FEAT_AES` on
    /// Apple Silicon, `AES-NI` on Intel Macs). Per contract §Write, a client
    /// lists `aes256gcm` ONLY when its CPU has AES instructions.
    package static func hasHardwareAes() -> Bool {
        #if arch(arm64)
        sysctlInt32("hw.optional.arm.FEAT_AES") != 0
        #elseif arch(x86_64)
        sysctlInt32("hw.optional.aes") != 0
        #else
        false
        #endif
    }

    /// Supported media-lane AEAD ciphers in preference order.
    package static func supportedAeads() -> [MediaAead] {
        MediaCrypto.preferredAeads(hardwareAesAvailable: hasHardwareAes())
    }

    /// Video codecs this Mac can decode in preference order, favouring HEVC
    /// when hardware decode is available and always retaining H.264.
    package static func supportedVideoCapabilities(refreshHz: Int) -> [ScreenViewerVideoCap] {
        let clampedRefresh = max(30, min(240, refreshHz))
        let hevcHw = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let h264Hw = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
        let hevcCap = ScreenViewerVideoCap(
            codec: .hevc,
            maxWidth: 3840,
            maxHeight: 2160,
            maxFps: hevcHw ? min(120, clampedRefresh) : 60
        )
        let h264Cap = ScreenViewerVideoCap(
            codec: .h264,
            maxWidth: h264Hw ? 3840 : 1920,
            maxHeight: h264Hw ? 2160 : 1080,
            maxFps: h264Hw ? min(120, clampedRefresh) : 60
        )
        return hevcHw ? [hevcCap, h264Cap] : [h264Cap, hevcCap]
    }

    /// Build a complete viewer descriptor for `POST /api/screen`.
    package static func descriptor(
        port: UInt16,
        viewerSaltHex: String,
        displayWidth: Int,
        displayHeight: Int,
        refreshHz: Int,
        link: ScreenLinkKind = .wifi
    ) -> ScreenViewerDescriptor {
        let clampedWidth = max(640, displayWidth)
        let clampedHeight = max(360, displayHeight)
        let clampedRefresh = max(30, min(240, refreshHz))
        return ScreenViewerDescriptor(
            port: port,
            salt: viewerSaltHex,
            video: supportedVideoCapabilities(refreshHz: clampedRefresh),
            display: ScreenViewerDisplay(
                width: clampedWidth,
                height: clampedHeight,
                refreshHz: clampedRefresh
            ),
            audio: ScreenViewerAudioCap(codecs: ["opus"], maxChannels: ScreenMediaConstants.audioChannels),
            aead: supportedAeads(),
            link: link
        )
    }

    private static func sysctlInt32(_ name: String) -> Int32 {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname(name, &value, &size, nil, 0)
        return rc == 0 ? value : 0
    }
}

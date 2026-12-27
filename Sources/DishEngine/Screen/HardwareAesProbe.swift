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

/// Active Mac display characteristics used for Protocol 6 viewer negotiation.
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var width: Int
    package var height: Int
    package var refreshHz: Int
    package var supportsHdr10: Bool
    package var maxLuminanceNits: Int?

    package init(
        width: Int = 1920,
        height: Int = 1080,
        refreshHz: Int = 60,
        supportsHdr10: Bool = false,
        maxLuminanceNits: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.supportsHdr10 = supportsHdr10
        self.maxLuminanceNits = maxLuminanceNits
    }
}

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

    /// True when VideoToolbox hardware AV1 decode is supported (Apple Silicon M3+ / M4+).
    package static func supportsAv1HardwareDecode() -> Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    }

    /// True when VideoToolbox hardware HEVC Main10 (10-bit) decode is supported.
    package static func supportsHdr10HardwareDecode() -> Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    }

    /// Supported media-lane AEAD ciphers in preference order.
    package static func supportedAeads() -> [MediaAead] {
        MediaCrypto.preferredAeads(hardwareAesAvailable: hasHardwareAes())
    }

    /// Video codecs this Mac can decode in preference order (`AV1 > HEVC > H.264`
    /// when hardware decode is available), advertising `hdr10` and `4:4:4` support.
    package static func supportedVideoCapabilities(
        refreshHz: Int,
        displaySupportsHdr10: Bool = false
    ) -> [ScreenViewerVideoCap] {
        let clampedRefresh = max(30, min(240, refreshHz))
        let av1Hw = supportsAv1HardwareDecode()
        let hevcHw = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let h264Hw = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
        let chromaSupport: [ScreenChromaSubsampling] = [.yuv420, .yuv444]
        var caps: [ScreenViewerVideoCap] = []
        if av1Hw {
            caps.append(ScreenViewerVideoCap(
                codec: .av1,
                maxWidth: 3840,
                maxHeight: 2160,
                maxFps: min(120, clampedRefresh),
                hdr10: displaySupportsHdr10,
                chroma: chromaSupport
            ))
        }
        let hevcCap = ScreenViewerVideoCap(
            codec: .hevc,
            maxWidth: 3840,
            maxHeight: 2160,
            maxFps: hevcHw ? min(120, clampedRefresh) : 60,
            hdr10: hevcHw && displaySupportsHdr10,
            chroma: hevcHw ? chromaSupport : [.yuv420]
        )
        let h264Cap = ScreenViewerVideoCap(
            codec: .h264,
            maxWidth: h264Hw ? 3840 : 1920,
            maxHeight: h264Hw ? 2160 : 1080,
            maxFps: h264Hw ? min(120, clampedRefresh) : 60,
            hdr10: false,
            chroma: [.yuv420]
        )
        if hevcHw {
            caps.append(hevcCap)
            caps.append(h264Cap)
        } else {
            caps.append(h264Cap)
            caps.append(hevcCap)
        }
        return caps
    }

    /// Build a complete viewer descriptor for `POST /api/screen`.
    package static func descriptor(
        port: UInt16,
        viewerSaltHex: String,
        displayWidth: Int,
        displayHeight: Int,
        refreshHz: Int,
        displaySupportsHdr10: Bool = false,
        maxLuminanceNits: Int? = nil,
        link: ScreenLinkKind = .wifi,
        cursor: Bool = true,
        maxAudioChannels: Int = ScreenMediaConstants.maxAudioChannels
    ) -> ScreenViewerDescriptor {
        let clampedWidth = max(640, displayWidth)
        let clampedHeight = max(360, displayHeight)
        let clampedRefresh = max(30, min(240, refreshHz))
        let hdr10Ready = supportsHdr10HardwareDecode() && displaySupportsHdr10
        return ScreenViewerDescriptor(
            port: port,
            salt: viewerSaltHex,
            video: supportedVideoCapabilities(refreshHz: clampedRefresh, displaySupportsHdr10: displaySupportsHdr10),
            display: ScreenViewerDisplay(
                width: clampedWidth,
                height: clampedHeight,
                refreshHz: clampedRefresh,
                hdr10: hdr10Ready,
                maxLuminanceNits: hdr10Ready ? maxLuminanceNits : nil
            ),
            audio: ScreenViewerAudioCap(codecs: ["opus"], maxChannels: max(2, min(8, maxAudioChannels))),
            aead: supportedAeads(),
            link: link,
            cursor: cursor
        )
    }

    private static func sysctlInt32(_ name: String) -> Int32 {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname(name, &value, &size, nil, 0)
        return rc == 0 ? value : 0
    }
}

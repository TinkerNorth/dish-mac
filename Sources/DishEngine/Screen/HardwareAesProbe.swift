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

/// Active Mac display characteristics used for Protocol 6 / 7 viewer negotiation
/// and live D-103 `Auto (Max display)` summary display.
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var width: Int
    package var height: Int
    package var refreshHz: Int
    package var supportsHdr10: Bool
    package var isHdrCurrentlyActive: Bool
    package var maxLuminanceNits: Int?

    package init(
        width: Int = 1920,
        height: Int = 1080,
        refreshHz: Int = 60,
        supportsHdr10: Bool = false,
        isHdrCurrentlyActive: Bool = false,
        maxLuminanceNits: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.supportsHdr10 = supportsHdr10
        self.isHdrCurrentlyActive = isHdrCurrentlyActive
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

    /// True when VideoToolbox hardware HEVC Main 4:4:4 RExt decode succeeds (`APP-EDGE-22`).
    private static let hevc444HardwareSupported: Bool = probeHevc444HardwareDecode()

    /// True when VideoToolbox hardware HEVC 4:4:4 RExt decode is supported on this Mac.
    package static func supportsHevc444HardwareDecode() -> Bool {
        hevc444HardwareSupported
    }

    /// Video codecs this Mac can decode in preference order (`AV1 > HEVC > H.264`
    /// when hardware decode is available), advertising true native display resolution
    /// (5K Studio Display / 6K Pro Display XDR / ultrawide) and native refresh rates
    /// up to 240 Hz+ without artificial 4K or 120 Hz caps (D-103).
    package static func supportedVideoCapabilities(
        refreshHz: Int,
        displaySupportsHdr10: Bool = false,
        displayWidth: Int = 3840,
        displayHeight: Int = 2160
    ) -> [ScreenViewerVideoCap] {
        let clampedRefresh = max(30, min(480, refreshHz))
        let maxW = max(3840, min(7680, displayWidth))
        let maxH = max(2160, min(4320, displayHeight))
        let av1Hw = supportsAv1HardwareDecode()
        let hevcHw = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let h264Hw = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
        let hevcChroma: [ScreenChromaSubsampling] = hevcHw && hevc444HardwareSupported ? [.yuv420, .yuv444] : [.yuv420]
        var caps: [ScreenViewerVideoCap] = []
        if av1Hw {
            caps.append(ScreenViewerVideoCap(
                codec: .av1,
                maxWidth: maxW,
                maxHeight: maxH,
                maxFps: clampedRefresh,
                hdr10: displaySupportsHdr10,
                chroma: [.yuv420]
            ))
        }
        let hevcCap = ScreenViewerVideoCap(
            codec: .hevc,
            maxWidth: maxW,
            maxHeight: maxH,
            maxFps: hevcHw ? clampedRefresh : 60,
            hdr10: hevcHw && displaySupportsHdr10,
            chroma: hevcChroma
        )
        let h264Cap = ScreenViewerVideoCap(
            codec: .h264,
            maxWidth: h264Hw ? min(maxW, 4096) : 1920,
            maxHeight: h264Hw ? min(maxH, 2304) : 1080,
            maxFps: h264Hw ? clampedRefresh : 60,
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
        liveCodecSwitch: Bool = true,
        liveAudioSwitch: Bool = true,
        maxAudioChannels: Int = ScreenAudioOutputUnit.probeMaxOutputChannels()
    ) -> ScreenViewerDescriptor {
        let clampedWidth = max(640, displayWidth)
        let clampedHeight = max(360, displayHeight)
        let clampedRefresh = max(30, min(480, refreshHz))
        let hdr10Ready = supportsHdr10HardwareDecode() && displaySupportsHdr10
        let preferredCh = max(2, min(8, maxAudioChannels))
        return ScreenViewerDescriptor(
            port: port,
            salt: viewerSaltHex,
            video: supportedVideoCapabilities(
                refreshHz: clampedRefresh,
                displaySupportsHdr10: displaySupportsHdr10,
                displayWidth: clampedWidth,
                displayHeight: clampedHeight
            ),
            display: ScreenViewerDisplay(
                width: clampedWidth,
                height: clampedHeight,
                refreshHz: clampedRefresh,
                hdr10: hdr10Ready,
                maxLuminanceNits: hdr10Ready ? maxLuminanceNits : nil
            ),
            // ERR-WIRE-01: always advertise maxChannels: 8 (decoder supports BS.775 fold-down),
            // preferredChannels: probed device default, and top-level liveAudioSwitch: true!
            audio: ScreenViewerAudioCap(
                codecs: ["opus"],
                maxChannels: ScreenMediaConstants.maxAudioChannels,
                preferredChannels: preferredCh
            ),
            aead: supportedAeads(),
            link: link,
            cursor: cursor,
            liveCodecSwitch: liveCodecSwitch,
            liveAudioSwitch: liveAudioSwitch
        )
    }

    /// Probes real VideoToolbox hardware HEVC Main 4:4:4 RExt decode support using a
    /// minimal 16×16 RExt parameter set (`profile_idc = 4`, `chroma_format_idc = 3`).
    private static func probeHevc444HardwareDecode() -> Bool {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
              let formatDesc = makeHevc444ProbeFormatDescription() else { return false }
        let spec: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: kCFBooleanTrue as Any
        ]
        var session: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        return created == noErr
    }

    private static func makeHevc444ProbeFormatDescription() -> CMVideoFormatDescription? {
        let vps: [UInt8] = [
            0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00,
            0x90, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0x95, 0x98, 0x09
        ]
        let sps: [UInt8] = [
            0x42, 0x01, 0x01, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00, 0x90, 0x00, 0x00,
            0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0xA0, 0x10, 0x80, 0x40, 0x41, 0xFE, 0x4D, 0x90
        ]
        let pps: [UInt8] = [0x44, 0x01, 0xC1, 0x73, 0xD1, 0x89]
        var formatDesc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBufferPointer { vBuf in
            sps.withUnsafeBufferPointer { sBuf in
                pps.withUnsafeBufferPointer { pBuf in
                    guard let vBase = vBuf.baseAddress, let sBase = sBuf.baseAddress, let pBase = pBuf.baseAddress else {
                        return OSStatus(paramErr)
                    }
                    let ptrs: [UnsafePointer<UInt8>] = [vBase, sBase, pBase]
                    let sizes: [Int] = [vBuf.count, sBuf.count, pBuf.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: ptrs,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }
        return status == noErr ? formatDesc : nil
    }

    private static func sysctlInt32(_ name: String) -> Int32 {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname(name, &value, &size, nil, 0)
        return rc == 0 ? value : 0
    }
}

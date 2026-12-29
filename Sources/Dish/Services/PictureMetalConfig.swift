// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure Metal pixel-format, color-space, EDR, YUV 4:4:4, and hardware cursor
// shader policy for Protocol 6/7 SDR NV12 (`420v`), YUV 4:4:4 (`444v`/`x444`),
// and 10-bit HDR10 P010 (`x420`) video frames.

import CoreVideo
import Foundation
import Metal
import QuartzCore

/// Sendable identifier for the CoreGraphics color space applied to `CAMetalLayer`.
enum PictureColorSpaceKind: Equatable, Sendable {
    case itur709
    case itur2100Pq

    var cgColorSpaceName: CFString {
        switch self {
        case .itur709: CGColorSpace.itur_709
        case .itur2100Pq: CGColorSpace.itur_2100_PQ
        }
    }
}

/// Active rendering mode selected from the incoming frame format and whether
/// the Mac's current display supports Extended Dynamic Range (EDR / HDR10).
enum PictureSurfaceMode: Equatable, Sendable {
    /// 8-bit NV12 (`420v`) or YUV 4:4:4 (`444v`) BT.709 limited-range -> BGRA8 BT.709.
    case sdrNv12
    /// 10-bit P010 (`x420`) or 10-bit 4:4:4 (`x444`) BT.2020 PQ -> BGR10A2 BT.2100 PQ with EDR enabled.
    case hdr10Passthrough
    /// 10-bit P010 / 4:4:4 BT.2020 PQ -> GPU ST 2084 tone-mapped BGRA8 BT.709 for SDR displays.
    case hdr10ToneMappedToSdr

    static func select(isHdr10Frame: Bool, displaySupportsEdr: Bool) -> PictureSurfaceMode {
        guard isHdr10Frame else { return .sdrNv12 }
        return displaySupportsEdr ? .hdr10Passthrough : .hdr10ToneMappedToSdr
    }

    var config: PictureSurfaceConfig {
        switch self {
        case .sdrNv12:
            PictureSurfaceConfig(
                mode: .sdrNv12,
                layerPixelFormat: .bgra8Unorm,
                colorSpace: .itur709,
                wantsExtendedDynamicRange: false,
                lumaPixelFormat: .r8Unorm,
                chromaPixelFormat: .rg8Unorm,
                fragmentFunctionName: "pictureFragmentSdr"
            )
        case .hdr10Passthrough:
            PictureSurfaceConfig(
                mode: .hdr10Passthrough,
                layerPixelFormat: .bgr10a2Unorm,
                colorSpace: .itur2100Pq,
                wantsExtendedDynamicRange: true,
                lumaPixelFormat: .r16Unorm,
                chromaPixelFormat: .rg16Unorm,
                fragmentFunctionName: "pictureFragmentHdr10Pq"
            )
        case .hdr10ToneMappedToSdr:
            PictureSurfaceConfig(
                mode: .hdr10ToneMappedToSdr,
                layerPixelFormat: .bgra8Unorm,
                colorSpace: .itur709,
                wantsExtendedDynamicRange: false,
                lumaPixelFormat: .r16Unorm,
                chromaPixelFormat: .rg16Unorm,
                fragmentFunctionName: "pictureFragmentHdr10ToSdr"
            )
        }
    }
}

/// Complete Metal layer & texture binding configuration for one surface mode.
struct PictureSurfaceConfig: Equatable, Sendable {
    let mode: PictureSurfaceMode
    let layerPixelFormat: MTLPixelFormat
    let colorSpace: PictureColorSpaceKind
    let wantsExtendedDynamicRange: Bool
    let lumaPixelFormat: MTLPixelFormat
    let chromaPixelFormat: MTLPixelFormat
    let fragmentFunctionName: String
}

/// MSL shaders for SDR NV12/4:4:4, 10-bit HDR10 PQ passthrough, HDR10->SDR tone mapping,
/// and hardware cursor RGBA32 alpha compositing.
enum PictureMetalShaders {

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float scaleX;
        float scaleY;
        float uvOriginX;
        float uvOriginY;
        float uvSizeX;
        float uvSizeY;
    };

    struct CursorUniforms {
        float2 originNdc;
        float2 sizeNdc;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut pictureVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        const float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vid].x * u.scaleX, positions[vid].y * u.scaleY, 0.0, 1.0);
        out.texCoord = float2(u.uvOriginX, u.uvOriginY) + uvs[vid] * float2(u.uvSizeX, u.uvSizeY);
        return out;
    }

    vertex VertexOut cursorVertex(uint vid [[vertex_id]], constant CursorUniforms &c [[buffer(0)]]) {
        const float2 unit[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        float2 u = unit[vid];
        float2 ndc = float2(c.originNdc.x + u.x * c.sizeNdc.x, c.originNdc.y - u.y * c.sizeNdc.y);
        VertexOut out;
        out.position = float4(ndc, 0.0, 1.0);
        out.texCoord = u;
        return out;
    }

    fragment float4 cursorFragment(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> cursorTex [[texture(0)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        return cursorTex.sample(s, in.texCoord);
    }

    // 203-nit ITU-R BT.2020 SMPTE ST 2084 PQ cursor shader for HDR10 passthrough (`APP-EDGE-20`):
    // converts sRGB cursor RGBA -> linear -> BT.2020 -> 203-nit PQ so cursor never clips to 10,000 nits.
    fragment float4 cursorPqFragment(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> cursorTex [[texture(0)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 c = cursorTex.sample(s, in.texCoord);
        float3 srgb = saturate(c.rgb);
        float3 lin709 = select(
            srgb / 12.92,
            pow((srgb + 0.055) / 1.055, float3(2.4)),
            srgb > float3(0.04045)
        );
        float3 lin2020 = max(
            float3(
                0.6274040 * lin709.r + 0.3292820 * lin709.g + 0.0433136 * lin709.b,
                0.0690970 * lin709.r + 0.9195400 * lin709.g + 0.0113612 * lin709.b,
                0.0163916 * lin709.r + 0.0880132 * lin709.g + 0.8955950 * lin709.b
            ),
            float3(0.0)
        );
        constexpr float m1 = 0.1593017578125;
        constexpr float m2 = 78.84375;
        constexpr float c1 = 0.8359375;
        constexpr float c2 = 18.8515625;
        constexpr float c3 = 18.6875;
        float3 y = pow(lin2020 * (203.0 / 10000.0), float3(m1));
        float3 pq = pow((float3(c1) + float3(c2) * y) / (float3(1.0) + float3(c3) * y), float3(m2));
        return float4(saturate(pq), c.a);
    }

    // ITU-R BT.709 limited-range NV12 / 4:4:4 (Y in [16..235], Cb/Cr in [16..240] centered at 128).
    fragment float4 pictureFragmentSdr(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float y = (lumaTex.sample(s, in.texCoord).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 cbcr = chromaTex.sample(s, in.texCoord).rg - float2(128.0 / 255.0);
        float r = y + 1.79274107 * cbcr.y;
        float g = y - 0.21324861 * cbcr.x - 0.53290933 * cbcr.y;
        float b = y + 2.11240179 * cbcr.x;
        return float4(saturate(float3(r, g, b)), 1.0);
    }

    // CoreVideo x420 / x444 (MSB-aligned 10-bit P010) BT.2020 NCL limited range -> non-linear PQ R'G'B'.
    static inline float3 decodeP010Bt2020Pq(
        float2 uv,
        texture2d<float, access::sample> lumaTex,
        texture2d<float, access::sample> chromaTex
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float y = (lumaTex.sample(s, uv).r - (4096.0 / 65535.0)) * (65535.0 / 56064.0);
        float2 cbcr = (chromaTex.sample(s, uv).rg - float2(32768.0 / 65535.0)) * (65535.0 / 57344.0);
        float r = y + 1.4746 * cbcr.y;
        float g = y - 0.16455313 * cbcr.x - 0.57135313 * cbcr.y;
        float b = y + 1.8814 * cbcr.x;
        return saturate(float3(r, g, b));
    }

    // 10-bit PQ BT.2020 direct passthrough to a CGColorSpace.itur_2100_PQ EDR layer.
    fragment float4 pictureFragmentHdr10Pq(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]]
    ) {
        float3 pqRgb = decodeP010Bt2020Pq(in.texCoord, lumaTex, chromaTex);
        return float4(pqRgb, 1.0);
    }

    // 10-bit PQ BT.2020 -> linear light (ST 2084 EOTF) -> BT.709 gamut -> Reinhard tone map -> sRGB OETF.
    fragment float4 pictureFragmentHdr10ToSdr(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]]
    ) {
        float3 pq = decodeP010Bt2020Pq(in.texCoord, lumaTex, chromaTex);
        constexpr float m1 = 0.1593017578125;
        constexpr float m2 = 78.84375;
        constexpr float c1 = 0.8359375;
        constexpr float c2 = 18.8515625;
        constexpr float c3 = 18.6875;
        float3 p = pow(max(pq, float3(0.0)), float3(1.0 / m2));
        float3 num = max(p - float3(c1), float3(0.0));
        float3 den = max(float3(c2) - float3(c3) * p, float3(1e-6));
        float3 lin2020 = pow(num / den, float3(1.0 / m1)) * (10000.0 / 203.0);

        float3 lin709 = float3(
             1.6604910 * lin2020.r - 0.5876411 * lin2020.g - 0.0728499 * lin2020.b,
            -0.1245505 * lin2020.r + 1.1328999 * lin2020.g - 0.0083494 * lin2020.b,
            -0.0181508 * lin2020.r - 0.1005789 * lin2020.g + 1.1187297 * lin2020.b
        );
        lin709 = max(lin709, float3(0.0));
        // Extended Reinhard shoulder (white point 5.0 ~= 1000 nits over 203-nit diffuse white).
        float3 mapped = saturate((lin709 * (1.0 + lin709 / 25.0)) / (1.0 + lin709));
        float3 srgb = select(
            12.92 * mapped,
            1.055 * pow(mapped, float3(1.0 / 2.4)) - 0.055,
            mapped > float3(0.0031308)
        );
        return float4(saturate(srgb), 1.0);
    }
    """
}

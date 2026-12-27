// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Thread-safe CoreGraphics standard cursor GPU texture bank owned exclusively
// by `ScreenRenderThread` so `CURSOR_FLAG_STANDARD_SHAPE` (`0x04`) renders
// crisp high-contrast cursors with zero AppKit main-thread round-trips.

import DishCore
import Foundation
import Metal
import QuartzCore

struct StandardCursorTexture {
    let texture: MTLTexture
    let width: Int
    let height: Int
    let hotspotX: Int
    let hotspotY: Int
}

struct StandardCursorRaster {
    let rgba: [UInt8]
    let width: Int
    let height: Int
    let hotspotX: Int
    let hotspotY: Int
}

/// Lazily caches pre-baked GPU `MTLTexture`s for each `ScreenStandardCursorShape`.
struct StandardCursorTextureBank {
    private var cache: [ScreenStandardCursorShape: StandardCursorTexture] = [:]

    mutating func clear() {
        cache.removeAll(keepingCapacity: false)
    }

    mutating func texture(
        for shape: ScreenStandardCursorShape,
        device: MTLDevice
    ) -> StandardCursorTexture? {
        guard shape != .custom else { return nil }
        if let existing = cache[shape] {
            return existing
        }
        guard let raster = Self.rasterize(shape: shape) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: raster.width,
            height: raster.height,
            mipmapped: false
        )
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        raster.rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, raster.width, raster.height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: raster.width * 4
            )
        }
        let entry = StandardCursorTexture(
            texture: tex,
            width: raster.width,
            height: raster.height,
            hotspotX: raster.hotspotX,
            hotspotY: raster.hotspotY
        )
        cache[shape] = entry
        return entry
    }

    /// Thread-safe procedural CoreGraphics rasterization into a 32x32 RGBA8 buffer.
    static func rasterize(shape: ScreenStandardCursorShape) -> StandardCursorRaster? {
        let size = 32
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let hotspot = Self.hotspot(for: shape)
        let ok: Bool = rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: size,
                      height: size,
                      bitsPerComponent: 8,
                      bytesPerRow: size * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(size))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setAllowsAntialiasing(true)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            drawShape(shape, in: ctx)
            return true
        }
        guard ok else { return nil }
        return StandardCursorRaster(
            rgba: rgba,
            width: size,
            height: size,
            hotspotX: hotspot.x,
            hotspotY: hotspot.y
        )
    }

    private static func hotspot(for shape: ScreenStandardCursorShape) -> (x: Int, y: Int) {
        switch shape {
        case .arrow, .custom: (4, 3)
        case .hand: (11, 3)
        case .ibeam, .crosshair, .resizeNS, .resizeEW, .resizeNESW, .resizeNWSE, .move, .wait, .notAllowed: (16, 16)
        }
    }

    private static func drawShape(_ shape: ScreenStandardCursorShape, in ctx: CGContext) {
        switch shape {
        case .arrow, .custom:
            drawArrow(in: ctx)
        case .ibeam:
            drawIBeam(in: ctx)
        case .hand:
            drawHand(in: ctx)
        case .crosshair:
            drawCrosshair(in: ctx)
        case .resizeNS:
            drawDoubleArrow(in: ctx, angle: 0)
        case .resizeEW:
            drawDoubleArrow(in: ctx, angle: .pi / 2)
        case .resizeNESW:
            drawDoubleArrow(in: ctx, angle: .pi / 4)
        case .resizeNWSE:
            drawDoubleArrow(in: ctx, angle: -.pi / 4)
        case .move:
            drawDoubleArrow(in: ctx, angle: 0)
            drawDoubleArrow(in: ctx, angle: .pi / 2)
        case .wait:
            drawRing(in: ctx, slashed: false)
        case .notAllowed:
            drawRing(in: ctx, slashed: true)
        }
    }

    private static let cursorWhiteRgba: [CGFloat] = [1, 1, 1, 1]
    private static let cursorDarkRgba: [CGFloat] = [0.06, 0.06, 0.07, 1]
    private static let cursorDenyRgba: [CGFloat] = [0.85, 0.16, 0.16, 1]

    private static func strokeAndFill(_ path: CGPath, in ctx: CGContext, strokeWidth: CGFloat = 2.6) {
        ctx.addPath(path)
        ctx.setStrokeColor(cursorWhiteRgba)
        ctx.setLineWidth(strokeWidth)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setFillColor(cursorDarkRgba)
        ctx.fillPath()
    }

    private static func drawArrow(in ctx: CGContext) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 4, y: 3))
        path.addLine(to: CGPoint(x: 4, y: 24))
        path.addLine(to: CGPoint(x: 9.5, y: 19))
        path.addLine(to: CGPoint(x: 13.5, y: 27))
        path.addLine(to: CGPoint(x: 16.5, y: 25.5))
        path.addLine(to: CGPoint(x: 12.5, y: 17.5))
        path.addLine(to: CGPoint(x: 19.5, y: 17.5))
        path.closeSubpath()
        strokeAndFill(path, in: ctx)
    }

    private static func drawIBeam(in ctx: CGContext) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 11, y: 6))
        path.addLine(to: CGPoint(x: 21, y: 6))
        path.move(to: CGPoint(x: 16, y: 6))
        path.addLine(to: CGPoint(x: 16, y: 26))
        path.move(to: CGPoint(x: 11, y: 26))
        path.addLine(to: CGPoint(x: 21, y: 26))
        ctx.addPath(path)
        ctx.setStrokeColor(cursorWhiteRgba)
        ctx.setLineWidth(4.0)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(cursorDarkRgba)
        ctx.setLineWidth(2.0)
        ctx.strokePath()
    }

    private static func drawHand(in ctx: CGContext) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 11, y: 3))
        path.addLine(to: CGPoint(x: 11, y: 16))
        path.addLine(to: CGPoint(x: 7, y: 13.5))
        path.addLine(to: CGPoint(x: 5.5, y: 16))
        path.addLine(to: CGPoint(x: 11, y: 25))
        path.addLine(to: CGPoint(x: 22, y: 25))
        path.addLine(to: CGPoint(x: 24, y: 15))
        path.addLine(to: CGPoint(x: 21, y: 11.5))
        path.addLine(to: CGPoint(x: 14.5, y: 11.5))
        path.addLine(to: CGPoint(x: 14.5, y: 3))
        path.closeSubpath()
        strokeAndFill(path, in: ctx)
    }

    private static func drawCrosshair(in ctx: CGContext) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 16, y: 5))
        path.addLine(to: CGPoint(x: 16, y: 27))
        path.move(to: CGPoint(x: 5, y: 16))
        path.addLine(to: CGPoint(x: 27, y: 16))
        ctx.addPath(path)
        ctx.setStrokeColor(cursorWhiteRgba)
        ctx.setLineWidth(4.0)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(cursorDarkRgba)
        ctx.setLineWidth(2.0)
        ctx.strokePath()
    }

    private static func drawDoubleArrow(in ctx: CGContext, angle: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: 16, y: 16)
        ctx.rotate(by: angle)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -11))
        path.addLine(to: CGPoint(x: 5, y: -5))
        path.addLine(to: CGPoint(x: 1.8, y: -5))
        path.addLine(to: CGPoint(x: 1.8, y: 5))
        path.addLine(to: CGPoint(x: 5, y: 5))
        path.addLine(to: CGPoint(x: 0, y: 11))
        path.addLine(to: CGPoint(x: -5, y: 5))
        path.addLine(to: CGPoint(x: -1.8, y: 5))
        path.addLine(to: CGPoint(x: -1.8, y: -5))
        path.addLine(to: CGPoint(x: -5, y: -5))
        path.closeSubpath()
        strokeAndFill(path, in: ctx, strokeWidth: 2.2)
        ctx.restoreGState()
    }

    private static func drawRing(in ctx: CGContext, slashed: Bool) {
        let rect = CGRect(x: 7, y: 7, width: 18, height: 18)
        ctx.setStrokeColor(cursorWhiteRgba)
        ctx.setLineWidth(4.6)
        ctx.strokeEllipse(in: rect)
        ctx.setStrokeColor(cursorDarkRgba)
        ctx.setLineWidth(2.4)
        ctx.strokeEllipse(in: rect)
        if slashed {
            ctx.move(to: CGPoint(x: 10, y: 10))
            ctx.addLine(to: CGPoint(x: 22, y: 22))
            ctx.setStrokeColor(cursorWhiteRgba)
            ctx.setLineWidth(4.4)
            ctx.strokePath()
            ctx.move(to: CGPoint(x: 10, y: 10))
            ctx.addLine(to: CGPoint(x: 22, y: 22))
            ctx.setStrokeColor(cursorDenyRgba)
            ctx.setLineWidth(2.2)
            ctx.strokePath()
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// DishTokens.swift. Generated from the Dish design tokens (tokens/src/dish.resolver.json). Do not edit by hand.
// One package for iOS, iPadOS, tvOS and macOS: colours are dynamic (dark/light), fonts map roles to the
// platform's text styles, so iOS sizes follow Dynamic Type, tvOS gets 10-foot sizes and macOS gets its own sizes.

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum DishColor {
    public static let background = Color(dishDark: DishHexColor(0x060818), light: DishHexColor(0xF2F4F8))
    public static let surface = Color(dishDark: DishHexColor(0x0C1027), light: DishHexColor(0xFFFFFF))
    public static let surfaceDim = Color(dishDark: DishHexColor(0x131A3A), light: DishHexColor(0xE7ECF6))
    public static let surfaceFloating = Color(dishDark: DishHexColor(0x131A3A), light: DishHexColor(0xFFFFFF))
    public static let controlFill = Color(dishDark: DishHexColor(0x33384E), light: DishHexColor(0xE7ECF6))
    public static let onSurface = Color(dishDark: DishHexColor(0xE6ECFF), light: DishHexColor(0x0C1430))
    /// Increase Contrast (D-60)
    public static let muted = Color(
        dishDark: DishHexColor(0x93A0C8),
        light: DishHexColor(0x5A6680),
        increasedDark: DishHexColor(0xA4AFD3),
        increasedLight: DishHexColor(0x3B4560)
    )
    /// Increase Contrast (D-60)
    public static let mutedStrong = Color(
        dishDark: DishHexColor(0xA4AFD3),
        light: DishHexColor(0x4B566E),
        increasedDark: DishHexColor(0xE6ECFF),
        increasedLight: DishHexColor(0x0C1430)
    )
    public static let disabled = Color(dishDark: DishHexColor(0x6C7799), light: DishHexColor(0x8A93A6))
    public static let disabledFill = Color(
        dishDark: DishHexColor(0xE6ECFF, alpha: 0.12),
        light: DishHexColor(0x0C1430, alpha: 0.12)
    )
    public static let primary = Color(dishDark: DishHexColor(0x4FE3FF), light: DishHexColor(0x0D748E))
    public static let primaryStrong = Color(dishDark: DishHexColor(0x2C93AD), light: DishHexColor(0x0A5E73))
    public static let onPrimary = Color(dishDark: DishHexColor(0x060818), light: DishHexColor(0xFFFFFF))
    public static let primaryFill = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.14),
        light: DishHexColor(0x0D748E, alpha: 0.14)
    )
    public static let onPrimaryFill = Color(dishDark: DishHexColor(0x4FE3FF), light: DishHexColor(0x0A5E73))
    public static let outline = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.18),
        light: DishHexColor(0x0D748E, alpha: 0.2)
    )
    public static let outlineStrong = Color(dishDark: DishHexColor(0x6C7799), light: DishHexColor(0x7E889D))
    /// Increase Contrast (D-60)
    public static let outlineSubtle = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.12),
        light: DishHexColor(0x0D748E, alpha: 0.12),
        increasedDark: DishHexColor(0x6C7799),
        increasedLight: DishHexColor(0x7E889D)
    )
    public static let success = Color(dishDark: DishHexColor(0x22C55E), light: DishHexColor(0x197B39))
    public static let successFill = Color(
        dishDark: DishHexColor(0x22C55E, alpha: 0.16),
        light: DishHexColor(0x197B39, alpha: 0.16)
    )
    public static let warning = Color(dishDark: DishHexColor(0xF59E0B), light: DishHexColor(0x916019))
    public static let warningFill = Color(
        dishDark: DishHexColor(0xF59E0B, alpha: 0.16),
        light: DishHexColor(0x916019, alpha: 0.16)
    )
    public static let error = Color(dishDark: DishHexColor(0xFF6B5C), light: DishHexColor(0xC0392B))
    public static let errorFill = Color(
        dishDark: DishHexColor(0xFF6B5C, alpha: 0.16),
        light: DishHexColor(0xC0392B, alpha: 0.16)
    )
    public static let pulse = Color(dishDark: DishHexColor(0xFF6FB5), light: DishHexColor(0xB83B77))
    public static let pulseFill = Color(
        dishDark: DishHexColor(0xFF6FB5, alpha: 0.12),
        light: DishHexColor(0xB83B77, alpha: 0.12)
    )
    public static let brandGlyph = Color(dishDark: DishHexColor(0x8FCFE3), light: DishHexColor(0x2F7E96))
    public static let scrim = Color(
        dishDark: DishHexColor(0x060818, alpha: 0.8),
        light: DishHexColor(0x060818, alpha: 0.56)
    )
    public static let hoverWash = Color(
        dishDark: DishHexColor(0xE6ECFF, alpha: 0.08),
        light: DishHexColor(0x0C1430, alpha: 0.08)
    )
    public static let pressWash = Color(
        dishDark: DishHexColor(0xE6ECFF, alpha: 0.12),
        light: DishHexColor(0x0C1430, alpha: 0.12)
    )
    public static let dimBackground = Color(dishDark: DishHexColor(0x000000), light: DishHexColor(0x000000))
    public static let dimText = Color(dishDark: DishHexColor(0x8F8A80), light: DishHexColor(0x8F8A80))
    public static let dimCard = Color(dishDark: DishHexColor(0x0A0E1C), light: DishHexColor(0x0A0E1C))
    public static let pictureGround = Color(dishDark: DishHexColor(0x000000), light: DishHexColor(0x000000))
    public static let padFaceGreen = Color(dishDark: DishHexColor(0x7DB82A), light: DishHexColor(0x7DB82A))
    public static let padFaceRed = Color(dishDark: DishHexColor(0xE8492F), light: DishHexColor(0xE8492F))
    public static let padFaceBlue = Color(dishDark: DishHexColor(0x1E9BEA), light: DishHexColor(0x1E9BEA))
    public static let padFaceYellow = Color(dishDark: DishHexColor(0xF5A623), light: DishHexColor(0xF5A623))
    public static let padFacePink = Color(dishDark: DishHexColor(0xE86AA8), light: DishHexColor(0xE86AA8))
    public static let padThumb = Color(dishDark: DishHexColor(0x283160), light: DishHexColor(0x283160))
    public static let padGlow = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.28),
        light: DishHexColor(0x4FE3FF, alpha: 0.28)
    )
    public static let touchpadOutline = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.7),
        light: DishHexColor(0x0D748E, alpha: 0.7)
    )
    public static let touchpadFinger = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.86),
        light: DishHexColor(0x0D748E, alpha: 0.86)
    )
    public static let sessionPillFill = Color(
        dishDark: DishHexColor(0x22C55E, alpha: 0.16),
        light: DishHexColor(0x197B39, alpha: 0.16)
    )
    public static let sessionPillText = Color(dishDark: DishHexColor(0xE6ECFF), light: DishHexColor(0x0C1430))
    public static let micChipLive = Color(dishDark: DishHexColor(0xFF6B5C), light: DishHexColor(0x9C271B))
    public static let artScrim = Color(
        dishDark: DishHexColor(0x060818, alpha: 0.8),
        light: DishHexColor(0x060818, alpha: 0.8)
    )
    public static let artOnScrim = Color(dishDark: DishHexColor(0xE6ECFF), light: DishHexColor(0xE6ECFF))
    public static let telemetryHudScrim = Color(
        dishDark: DishHexColor(0x060818, alpha: 0.92),
        light: DishHexColor(0x060818, alpha: 0.92)
    )
    public static let telemetryHudBorder = Color(dishDark: DishHexColor(0x6C7799), light: DishHexColor(0x6C7799))
    public static let telemetryHudText = Color(dishDark: DishHexColor(0xE6ECFF), light: DishHexColor(0xE6ECFF))
    public static let telemetryHudMuted = Color(dishDark: DishHexColor(0x93A0C8), light: DishHexColor(0x93A0C8))
    public static let playOverlayScrim = Color(
        dishDark: DishHexColor(0x000000, alpha: 0.68),
        light: DishHexColor(0x000000, alpha: 0.68)
    )
    /// Increase Contrast (D-60)
    public static let playSummonHandle = Color(
        dishDark: DishHexColor(0xFFFFFF, alpha: 0.28),
        light: DishHexColor(0xFFFFFF, alpha: 0.28),
        increasedDark: DishHexColor(0xFFFFFF, alpha: 0.6),
        increasedLight: DishHexColor(0xFFFFFF, alpha: 0.6)
    )
    public static let artTopScrim = Color(
        dishDark: DishHexColor(0x060818, alpha: 0.65),
        light: DishHexColor(0x060818, alpha: 0.65)
    )
    public static let padArrangeScrim = Color(
        dishDark: DishHexColor(0x000000, alpha: 0.18),
        light: DishHexColor(0x000000, alpha: 0.18)
    )
    public static let touchCursorReticle = Color(dishDark: DishHexColor(0x4FE3FF), light: DishHexColor(0x4FE3FF))
    public static let padOverlayFill = Color(
        dishDark: DishHexColor(0x060818, alpha: 0.32),
        light: DishHexColor(0x060818, alpha: 0.32)
    )
    public static let padOverlayStroke = Color(
        dishDark: DishHexColor(0xE6ECFF, alpha: 0.78),
        light: DishHexColor(0xE6ECFF, alpha: 0.78)
    )
    public static let padOverlayHalo = Color(
        dishDark: DishHexColor(0x000000, alpha: 0.5),
        light: DishHexColor(0x000000, alpha: 0.5)
    )
    public static let padOverlayActiveFill = Color(
        dishDark: DishHexColor(0x4FE3FF, alpha: 0.4),
        light: DishHexColor(0x4FE3FF, alpha: 0.4)
    )
    public static let qrQuietZone = Color(dishDark: DishHexColor(0xFFFFFF), light: DishHexColor(0xFFFFFF))
    public static let qrModule = Color(dishDark: DishHexColor(0x000000), light: DishHexColor(0x000000))
}

/// Theme-invariant dark-cinema Play Pill and live overlay chrome colour roles (D-110).
public enum DishPlayPillColors {
    /// Increase Contrast (D-60)
    public static let surface = Color(
        dishDark: DishHexColor(0x0C1027, alpha: 0.92),
        light: DishHexColor(0x0C1027, alpha: 0.92),
        increasedDark: DishHexColor(0x0C1027, alpha: 0.98),
        increasedLight: DishHexColor(0x0C1027, alpha: 0.98)
    )
    public static let text = Color(dishDark: DishHexColor(0xE6ECFF), light: DishHexColor(0xE6ECFF))
    /// Increase Contrast (D-60)
    public static let muted = Color(
        dishDark: DishHexColor(0x93A0C8),
        light: DishHexColor(0x93A0C8),
        increasedDark: DishHexColor(0xE6ECFF),
        increasedLight: DishHexColor(0xE6ECFF)
    )
    public static let success = Color(dishDark: DishHexColor(0x4ADE80), light: DishHexColor(0x4ADE80))
    /// Increase Contrast (D-60)
    public static let disabled = Color(
        dishDark: DishHexColor(0x6C7799),
        light: DishHexColor(0x6C7799),
        increasedDark: DishHexColor(0x93A0C8),
        increasedLight: DishHexColor(0x93A0C8)
    )
    public static let keySurface = Color(dishDark: DishHexColor(0x242B3D), light: DishHexColor(0x242B3D))
    /// Increase Contrast (D-60)
    public static let border = Color(
        dishDark: DishHexColor(0x6C7799),
        light: DishHexColor(0x6C7799),
        increasedDark: DishHexColor(0xE6ECFF),
        increasedLight: DishHexColor(0xE6ECFF)
    )
}

/// A deterministic dark-cinema fallback art gradient stop pair (D-104, D-108).
public struct DishFallbackStop: Sendable {
    public let start: Color
    public let end: Color

    public init(start: Color, end: Color) {
        self.start = start
        self.end = end
    }
}

public enum DishFallbackPalette {
    public static let stops: [DishFallbackStop] = [
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x141B3A), light: DishHexColor(0x141B3A)),
            end: Color(dishDark: DishHexColor(0x0A0E22), light: DishHexColor(0x0A0E22))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x0F2933), light: DishHexColor(0x0F2933)),
            end: Color(dishDark: DishHexColor(0x08161E), light: DishHexColor(0x08161E))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x261738), light: DishHexColor(0x261738)),
            end: Color(dishDark: DishHexColor(0x120B1F), light: DishHexColor(0x120B1F))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x162442), light: DishHexColor(0x162442)),
            end: Color(dishDark: DishHexColor(0x0B1224), light: DishHexColor(0x0B1224))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x301E16), light: DishHexColor(0x301E16)),
            end: Color(dishDark: DishHexColor(0x170E0B), light: DishHexColor(0x170E0B))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x122B22), light: DishHexColor(0x122B22)),
            end: Color(dishDark: DishHexColor(0x091712), light: DishHexColor(0x091712))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x331622), light: DishHexColor(0x331622)),
            end: Color(dishDark: DishHexColor(0x180A11), light: DishHexColor(0x180A11))
        ),
        DishFallbackStop(
            start: Color(dishDark: DishHexColor(0x1E2538), light: DishHexColor(0x1E2538)),
            end: Color(dishDark: DishHexColor(0x0F131F), light: DishHexColor(0x0F131F))
        ),
    ]
}

/// Dish's own text-size setting on the Mac (D-25), where macOS provides no Dynamic Type.
public enum DishTextSize: String, CaseIterable, Sendable {
    case `default`
    case large
}

public enum DishFont {
    #if os(macOS)
    public static let display = Font.title.bold()
    public static let title = Font.title2.weight(.semibold)
    public static let title3 = Font.title3.weight(.semibold)
    public static let heading = Font.headline
    public static let body = Font.body
    public static let detail = Font.callout
    public static let caption = Font.subheadline
    public static let eyebrow = Font.system(.caption, design: .monospaced).weight(.semibold)
    public static let mono = Font.system(.callout, design: .monospaced)
    public static let monoDetail = Font.system(.subheadline, design: .monospaced)
    public static let numeric = Font.system(.title, design: .monospaced).weight(.semibold).monospacedDigit()
    public static let eyebrowTracking: CGFloat = 1.2

    /// One rung up the macOS text ramp for Dish's Large text size (D-25).
    public enum Large {
        public static let display = Font.largeTitle.bold()
        public static let title = Font.title.weight(.semibold)
        public static let title3 = Font.title2.weight(.semibold)
        public static let heading = Font.title3.bold()
        public static let body = Font.title3
        public static let detail = Font.body
        public static let caption = Font.callout
        public static let eyebrow = Font.system(.subheadline, design: .monospaced).weight(.semibold)
        public static let mono = Font.system(.body, design: .monospaced)
        public static let monoDetail = Font.system(.callout, design: .monospaced)
        public static let numeric = Font.system(.largeTitle, design: .monospaced).weight(.semibold).monospacedDigit()
    }
    #elseif os(tvOS)
    public static let display = Font.system(size: 57, weight: .bold)
    public static let title = Font.system(size: 38, weight: .semibold)
    public static let heading = Font.system(size: 31, weight: .semibold)
    public static let body = Font.system(size: 29, weight: .regular)
    public static let subheadline = Font.system(size: 25, weight: .regular)
    public static let detail = Font.system(size: 23, weight: .regular)
    public static let caption = Font.system(size: 20, weight: .regular)
    public static let eyebrow = Font.system(size: 20, weight: .semibold, design: .monospaced)
    public static let mono = Font.system(size: 23, weight: .regular, design: .monospaced)
    public static let monoDetail = Font.system(size: 22, weight: .regular, design: .monospaced)
    public static let numeric = Font.system(size: 64, weight: .semibold, design: .monospaced).monospacedDigit()
    public static let hudMono = Font.system(size: 22, weight: .regular, design: .monospaced).monospacedDigit()
    public static let eyebrowTracking: CGFloat = 1.6
    #else
    public static let display = Font.largeTitle.bold()
    public static let title = Font.title2.bold()
    public static let heading = Font.headline
    public static let body = Font.body
    public static let subheadline = Font.subheadline
    public static let detail = Font.footnote
    public static let caption = Font.caption
    public static let eyebrow = Font.system(.caption, design: .monospaced).weight(.semibold)
    public static let mono = Font.system(.body, design: .monospaced)
    public static let monoDetail = Font.system(.footnote, design: .monospaced)
    public static let numeric = Font.system(.title2, design: .monospaced).weight(.semibold).monospacedDigit()
    public static let eyebrowTracking: CGFloat = 1.4
    #endif
}

public extension Font {
    /// Returns this font with tabular digits so changing numbers keep one width (D-38).
    var dishTabular: Font {
        monospacedDigit()
    }
}

public enum DishSpace {
    public static let s0: CGFloat = 0
    public static let s1: CGFloat = 2
    public static let s2: CGFloat = 4
    public static let s3: CGFloat = 6
    public static let s4: CGFloat = 8
    public static let s5: CGFloat = 10
    public static let s6: CGFloat = 12
    public static let s8: CGFloat = 16
    public static let s10: CGFloat = 20
    public static let s12: CGFloat = 24
    public static let s16: CGFloat = 32
    public static let s20: CGFloat = 40
    public static let s24: CGFloat = 48
    #if os(macOS)
    public static let cardInset: CGFloat = 12
    public static let cardInsetDense: CGFloat = 8
    public static let pageInset: CGFloat = 24
    #elseif os(tvOS)
    public static let cardInset: CGFloat = 24
    public static let cardInsetDense: CGFloat = 16
    public static let pageInset: CGFloat = 90
    public static let pageInsetVertical: CGFloat = 60
    #else
    public static let cardInset: CGFloat = 16
    public static let cardInsetDense: CGFloat = 12
    public static let pageInset: CGFloat = 16
    public static let pageInsetMedium: CGFloat = 24
    #endif
    public static let cardGap: CGFloat = 12
    public static let sectionGap: CGFloat = 24
    public static let rowGap: CGFloat = 4
    public static let clusterGap: CGFloat = 8
}

public enum DishRadius {
    public static let chip: CGFloat = 6
    public static let control: CGFloat = 6
    #if os(macOS)
    public static let card: CGFloat = 18
    public static let tile: CGFloat = 6
    #elseif os(tvOS)
    public static let card: CGFloat = 24
    public static let tile: CGFloat = 16
    #else
    public static let card: CGFloat = 26
    public static let tile: CGFloat = 10
    #endif
    public static let dialog: CGFloat = 10
    public static let floating: CGFloat = 24
    public static let pill: CGFloat = 999
    public static let bar: CGFloat = 2
}

public enum DishMotion {
    public static let instant = 0.08
    public static let fast = 0.12
    public static let normal = 0.25
    public static let pulse = 0.75
    public static let busy = 1.2
    public static let toast = 4.0
    public static let pressScale: CGFloat = 0.97
    public static let tvFocusScale: CGFloat = 1.07
    public static let handheldFocusScale: CGFloat = 1.04
    public static let press: Animation = .snappy
    public static let transition: Animation = .smooth
    public static let disabledOpacity = 0.38
    public static let touchOverlayDefaultOpacity = 0.4
    public static let touchOverlayActiveOpacity = 0.75
    public static let touchPillIdleOpacity = 0.24
}

public enum DishSize {
    #if os(macOS)
    public static let target: CGFloat = 32
    #elseif os(tvOS)
    public static let target: CGFloat = 66
    #else
    public static let target: CGFloat = 44
    #endif
    public static let tvFocusRing: CGFloat = 3
    public static let handheldNavBar: CGFloat = 48
    public static let handheldPromptBar: CGFloat = 36
    public static let statusDot: CGFloat = 8
    public static let glyphSm: CGFloat = 16
    public static let glyphMd: CGFloat = 20
    public static let glyphLg: CGFloat = 28
    public static let glyphXl: CGFloat = 40
    #if os(macOS)
    public static let railCompact: CGFloat = 52
    public static let railExpanded: CGFloat = 236
    public static let rowPointer: CGFloat = 44
    #endif
}

public enum DishLayout {
    public static let windowMedium: CGFloat = 600
    public static let windowExpanded: CGFloat = 840
    public static let windowLarge: CGFloat = 1200
    public static let windowXlarge: CGFloat = 1600
    public static let windowHeightCompact: CGFloat = 480
    public static let windowHeightMedium: CGFloat = 900
    public static let cardMinWidth: CGFloat = 328
    public static let contentMaxReading: CGFloat = 680
    public static let contentMaxGrid: CGFloat = 1440
    public static let sheetMaxWidth: CGFloat = 560
    public static let windowMinWidth: CGFloat = 640
    public static let windowMinHeight: CGFloat = 560
    public static let windowDefaultWidth: CGFloat = 1040
    public static let windowDefaultHeight: CGFloat = 660
    public static let desktopCardWidth: CGFloat = 340
    public static let setupColumn: CGFloat = 600
    public static let floatingBarMaxWidth: CGFloat = 520
    public static let tvSafeXApple: CGFloat = 90
    public static let tvSafeYApple: CGFloat = 60
    public static let tvSafeXAndroid: CGFloat = 48
    public static let tvSafeYAndroid: CGFloat = 27
    public static let tvDrawerWidth: CGFloat = 380
    public static let handheldDrawerWidth: CGFloat = 340
    public static let desktopInspectorWidth: CGFloat = 340
    public static let posterCardMinWidth: CGFloat = 156
    public static let tvHaloGutterAndroid: CGFloat = 16
    public static let tvHaloGutterApple: CGFloat = 24
    public static let tvPosterCardWidthAndroid: CGFloat = 140
    public static let tvLauncherCardWidthAndroid: CGFloat = 224
    public static let tvHeroCardMinWidth: CGFloat = 280
    public static let touchEdgeSafeInset: CGFloat = 24
    public static let touchExclusionMaxHeight: CGFloat = 200
}

/// A shadow (D-39): its colour follows the appearance; x, y and blur in points. SwiftUI's
/// `.shadow(color:radius:x:y:)` and Core Animation take half the blur as their radius.
/// Spread is 0 for every shadow, which SwiftUI has no parameter for.
public struct DishShadowStyle: Sendable {
    public let color: Color
    public let x: CGFloat
    public let y: CGFloat
    public let blur: CGFloat

    public var radius: CGFloat {
        blur / 2
    }

    public init(color: Color, x: CGFloat, y: CGFloat, blur: CGFloat) {
        self.color = color
        self.x = x
        self.y = y
        self.blur = blur
    }
}

public enum DishShadow {
    public static let floating = DishShadowStyle(
        color: Color(
            dishDark: DishHexColor(0x000000, alpha: 0.32),
            light: DishHexColor(0x0C1430, alpha: 0.16)
        ),
        x: 0,
        y: 6,
        blur: 16
    )
    public static let overlay = DishShadowStyle(
        color: Color(
            dishDark: DishHexColor(0x000000, alpha: 0.45),
            light: DishHexColor(0x0C1430, alpha: 0.2)
        ),
        x: 0,
        y: 12,
        blur: 32
    )
}

private struct DishRGBA {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double
}

private struct DishHexColor {
    let hex: UInt32
    let alpha: Double

    init(_ hex: UInt32, alpha: Double = 1) {
        self.hex = hex
        self.alpha = alpha
    }

    var rgba: DishRGBA {
        DishRGBA(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

private extension Color {
    /// A colour that follows the appearance: `dark` in Dark Mode, `light` otherwise.
    init(dishDark dark: DishHexColor, light: DishHexColor) {
        self.init(
            dishDark: dark,
            light: light,
            increasedDark: dark,
            increasedLight: light
        )
    }

    /// A colour that also follows Increase Contrast (D-53, D-60): the increased values while the
    /// person asks for more contrast, read on the iPhone and iPad from the trait collection's
    /// `accessibilityContrast`, and on the Mac from the system's high-contrast appearances.
    init(
        dishDark dark: DishHexColor,
        light: DishHexColor,
        increasedDark: DishHexColor,
        increasedLight: DishHexColor
    ) {
        let darkRGBA = dark.rgba
        let lightRGBA = light.rgba
        let highDarkRGBA = increasedDark.rgba
        let highLightRGBA = increasedLight.rgba
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            let increased = traits.accessibilityContrast == .high
            let isDark = traits.userInterfaceStyle == .dark
            let resolved = isDark
                ? (increased ? highDarkRGBA : darkRGBA)
                : (increased ? highLightRGBA : lightRGBA)
            return UIColor(
                red: resolved.red,
                green: resolved.green,
                blue: resolved.blue,
                alpha: resolved.alpha
            )
        })
        #elseif canImport(AppKit)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .aqua,
                .darkAqua,
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua
            ])
            let resolved: DishRGBA = switch match {
            case .accessibilityHighContrastDarkAqua?:
                highDarkRGBA
            case .accessibilityHighContrastAqua?:
                highLightRGBA
            case .darkAqua?:
                darkRGBA
            default:
                lightRGBA
            }
            return NSColor(
                srgbRed: resolved.red,
                green: resolved.green,
                blue: resolved.blue,
                alpha: resolved.alpha
            )
        })
        #endif
    }
}

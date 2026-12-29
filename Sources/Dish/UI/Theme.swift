// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishTokens
import SwiftUI

/// The palette, backed verbatim by `DishTokens` (`DishColor`), resolving dark,
/// light, and macOS Increase Contrast appearances (D-2, D-53, D-60).
enum DishTheme {
    static let background = DishColor.background
    static let surface = DishColor.surface
    static let surfaceDim = DishColor.surfaceDim
    static let surfaceFloating = DishColor.surfaceFloating
    static let pictureGround = DishColor.pictureGround
    static let primary = DishColor.primary
    static let primaryDark = DishColor.primaryStrong
    static let onPrimary = DishColor.onPrimary
    static let primaryFill = DishColor.primaryFill
    static let onPrimaryFill = DishColor.onPrimaryFill
    static let onSurface = DishColor.onSurface
    static let muted = DishColor.muted
    static let mutedStrong = DishColor.mutedStrong
    static let disabled = DishColor.disabled
    static let outline = DishColor.outline
    static let outlineStrong = DishColor.outlineStrong
    static let success = DishColor.success
    static let error = DishColor.error
    static let warning = DishColor.warning
    static let warningFill = DishColor.warningFill
    static let cardStroke = DishColor.outlineSubtle

    /// A hovered interactive surface.
    static let hoverWash = DishColor.hoverWash
    /// A pressed surface or outlined button.
    static let pressedFill = DishColor.pressWash
    /// A capability chip whose feature is on.
    static let chipFill = DishColor.primaryFill
    /// The inline error strip.
    static let errorFill = DishColor.errorFill
    /// The spinner's resting ring.
    static let spinnerTrack = Color(dark: 0x4FE3FF, light: 0x0D748E, alpha: 0.25)
    /// The indeterminate bar's track.
    static let barTrack = Color(dark: 0x4FE3FF, light: 0x0D748E, alpha: 0.22)
    /// A toast's drop shadow.
    static let shadow = DishShadow.floating.color
    /// The rail item of the destination on screen.
    static let railActiveFill = DishColor.primaryFill
    /// The shell's live session pill (D-69).
    static let pillFill = DishColor.sessionPillFill
    /// Foreground text inside the live session pill.
    static let pillText = DishColor.sessionPillText
    /// Live microphone mute chip accent.
    static let micChipLive = DishColor.micChipLive
    /// The wash under an in-page overlay.
    static let scrim = DishColor.scrim
    /// Soft edge gradient scrim under the on-demand Play command overlay (D-96).
    static let playOverlayScrim = DishColor.playOverlayScrim
    /// Theme-invariant dark-cinema Play pill & live overlay chrome roles (`DishPlayPillColors`, D-110).
    static let playPillSurface = DishPlayPillColors.surface
    static let playPillText = DishPlayPillColors.text
    static let playPillMuted = DishPlayPillColors.muted
    static let playPillBorder = DishPlayPillColors.border
    /// WCAG-verified artwork legibility scrim over cover/hero art (D-104).
    static let artScrim = DishColor.artScrim
    /// Invariant light ink drawn over `artScrim` in both dark and light themes (D-104).
    static let artOnScrim = DishColor.artOnScrim
    /// High-contrast dark capsule surface, border, and inks for the opt-in live Play telemetry HUD (D-96, D-105).
    static let telemetryHudFill = DishColor.telemetryHudScrim
    static let telemetryHudBorder = DishColor.telemetryHudBorder
    static let telemetryHudText = DishColor.telemetryHudText
    static let telemetryHudMuted = DishColor.telemetryHudMuted
    /// The one hue beyond the accent, kept for donations.
    static let pulse = DishColor.pulse

    /// The brand glyphs' fill, from the brand book rather than the UI accent.
    static let brandGlyph = DishColor.brandGlyph
    /// A glyph in its "off" state.
    static let brandGlyphOff = Color(dark: 0x8FCFE3, light: 0x2F7E96, alpha: 0.4)
    /// The Bluetooth rune in its "off" state.
    static let brandRuneOff = Color(dark: 0x8FCFE3, light: 0x2F7E96, alpha: 0.45)
    /// A glyph's white highlight.
    static let brandGlyphHighlight = Color(dark: 0xFFFFFF, light: 0xFFFFFF, alpha: 0.55)
    /// The highlight of a glyph in its "off" state.
    static let brandGlyphHighlightOff = Color(dark: 0xFFFFFF, light: 0xFFFFFF, alpha: 0.22)
    /// The dark cut under an "off" slash, for contrast on any ground.
    static let brandSlashCut = Color(dark: 0x0F1620, light: 0xF2F4F8)

    /// Deterministic 135-degree dark-cinema fallback art gradient backed by `DishFallbackPalette.stops` (D-104, D-108).
    static func fallbackGradient(index: Int) -> LinearGradient {
        let stops = DishFallbackPalette.stops
        let safeIndex = abs(index) % max(1, stops.count)
        let stop = stops[safeIndex]
        return LinearGradient(colors: [stop.start, stop.end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// The shell's measures, backed by `DishTokens` (`DishSize`, `DishLayout`, `DishRadius`).
enum DishSize {
    static let railExpanded = DishTokens.DishSize.railExpanded
    static let railCompact = DishTokens.DishSize.railCompact
    static let target = DishTokens.DishSize.target
    static let railGlyph: CGFloat = 18
    static let railItemHeight: CGFloat = 34
    static let railAccentBar: CGFloat = 3
    static let badge: CGFloat = 7
    /// Default window 1040 x 660, minimum 640 x 560 (D-65, D-80).
    static let windowDefaultWidth = DishLayout.windowDefaultWidth
    static let windowDefaultHeight = DishLayout.windowDefaultHeight
    static let windowMinWidth = DishLayout.windowMinWidth
    static let windowMinHeight = DishLayout.windowMinHeight
    /// Desktop cards are 340 pt wide at every window width (D-40).
    static let desktopCardWidth = DishLayout.desktopCardWidth
    /// Canonical reading, grid, setup, and overlay/sheet width caps (D-80 Law 5).
    static let contentMaxReading = DishLayout.contentMaxReading
    static let contentMaxGrid = DishLayout.contentMaxGrid
    static let setupColumn = DishLayout.setupColumn
    static let sheetMaxWidth = DishLayout.sheetMaxWidth
    /// Trailing 340 px non-sheet Inspector width for per-game detail & settings (D-103, D-104).
    static let desktopInspectorWidth = DishLayout.desktopInspectorWidth
    /// Minimum column width for 2:3 game poster cards in Library (D-104).
    static let posterCardMinWidth = DishLayout.posterCardMinWidth
    /// Maximum column width for 2:3 game poster cards in Library (D-104).
    static let posterCardMaxWidth: CGFloat = 220
    /// Pinned 16:9 launcher tile width in Library (D-104).
    static let launcherTileWidth: CGFloat = 240
    /// Maximum adaptive column width for 16:9 launcher tiles in Library (D-104).
    static let launcherTileMaxWidth: CGFloat = 320
    /// Pinned 16:9 launcher tile height in Library (D-104).
    static let launcherTileHeight: CGFloat = 135
    /// 16:9 hero banner height inside the 340 px Game Detail Inspector (D-104).
    static let heroBannerHeight: CGFloat = 190
    /// Compact corner badge radius inside poster cards (D-104).
    static let posterBadgeRadius: CGFloat = 4
    /// Minimum macOS card heights at Default and Large text sizes (mac.md, D-80, D-88).
    static let bindingCardHeightDefault: CGFloat = 218
    static let bindingCardHeightLarge: CGFloat = 250
    static let controllerCardHeightDefault: CGFloat = 178
    static let controllerCardHeightLarge: CGFloat = 202
    static let pcCardHeightDefault: CGFloat = 138
    static let pcCardHeightLarge: CGFloat = 154
    static let playCardHeightDefault: CGFloat = 174
    static let playCardHeightLarge: CGFloat = 190
    static let playAppTileHeightDefault: CGFloat = 70
    static let playAppTileHeightLarge: CGFloat = 78
    static let playSelectedBarWidth: CGFloat = 16
    static let playSelectedBarHeight: CGFloat = 3
    static let playSelectedBarInset: CGFloat = 3
    static let playSoundActiveBorder: CGFloat = 2
    static let playBarRadius = DishRadius.bar
    static let playPillRadius = DishRadius.pill
    static let playWindowDefaultWidth: CGFloat = 1280
    static let playWindowDefaultHeight: CGFloat = 720
    static let playWindowMinWidth: CGFloat = 480
    static let playWindowMinHeight: CGFloat = 270
    static let playPillTopInset: CGFloat = 16
    static let playPillHeight: CGFloat = 36
    static let playOverlayScrimHeight: CGFloat = 96
    static let playTelemetryClearance: CGFloat = 48
    static let cardTileDefault: CGFloat = 32
    static let cardTileLarge: CGFloat = 40
    static let cardTileGlyphLarge: CGFloat = 24
    static let cardLabelColDefault: CGFloat = 80
    static let cardLabelColLarge: CGFloat = 92
    static let cardActionButtonDefault: CGFloat = 28
    static let cardFixButtonDefault: CGFloat = 24
    static let cardFixButtonLarge: CGFloat = 28
    static let cardTargetLarge: CGFloat = 36
    static let cardDotLarge: CGFloat = 10
    static let cardStatusMarkDefault: CGFloat = 14
    static let cardStatusMarkLarge: CGFloat = 16
    static let cardSupportsGlyphDefault: CGFloat = 13
    static let cardSupportsGlyphLarge: CGFloat = 16
    static let cardFactRowDefault: CGFloat = 20
    static let cardFactRowLarge: CGFloat = 24
    static let cardBatteryColDefault: CGFloat = 60
    static let cardBatteryColLarge: CGFloat = 68
    /// Two-column content-pane breakpoints: Settings (>= 1040) and BindingEditor (>= 720, D-80 Law 5).
    static let wideBreakpoint: CGFloat = 1040
    static let bindingTwoColumnBreakpoint: CGFloat = 720
    static let hairline: CGFloat = 1
    static let selectedStroke: CGFloat = 1.5
    static let statusDot = DishTokens.DishSize.statusDot
    static let glyphMd = DishTokens.DishSize.glyphMd
    static let buttonSpinner: CGFloat = 12
    static let chipRadius = DishRadius.chip
    static let controlRadius = DishRadius.control
    static let tileRadius = DishRadius.tile
    static let cardRadius = DishRadius.card
    static let floatingRadius = DishRadius.floating
    static let floatingBarMaxWidth = DishLayout.floatingBarMaxWidth
    static let floatingClearance: CGFloat = 88
    static let slotMeterHeight: CGFloat = 6
    static let chipDash: CGFloat = 3
    static let overlayWidth: CGFloat = 380
    static let stepDot: CGFloat = 8
    static let welcomeColumn: CGFloat = 460
    static let welcomeMark: CGFloat = 64
    static let reportTextHeight: CGFloat = 96
    static let reportPreviewHeight: CGFloat = 280
}

/// The spacing scale, backed by `DishTokens.DishSpace`.
enum DishSpace {
    static let s1 = DishTokens.DishSpace.s1
    static let s2 = DishTokens.DishSpace.s2
    static let s3 = DishTokens.DishSpace.s3
    static let s4 = DishTokens.DishSpace.s4
    static let s5 = DishTokens.DishSpace.s5
    static let s6 = DishTokens.DishSpace.s6
    static let s8 = DishTokens.DishSpace.s8
    static let cardInset = DishTokens.DishSpace.cardInset
    static let cardGap = DishTokens.DishSpace.cardGap
    static let sectionGap = DishTokens.DishSpace.sectionGap
    static let page = DishTokens.DishSpace.pageInset
}

extension EnvironmentValues {
    @Entry var dishTextSize: DishTextSize = .default
}

/// Semantic font roles that step cleanly between Default and Large (D-25).
enum DishTypeRole: CaseIterable, Equatable, Sendable {
    case display
    case title
    case title3
    case heading
    case body
    case detail
    case caption
    case eyebrow
    case mono
    case monoDetail
    case numeric
    case tileGlyph
}

/// The dynamic type scale, backed by `DishTokens.DishFont` and `DishTokens.DishFont.Large` (D-25).
/// Views consume `.dishFont(_:tabular:weight:)` so every text role responds to `\.dishTextSize`.
enum DishFont {
    static func scaled(
        _ role: DishTypeRole,
        for size: DishTextSize,
        tabular: Bool = false,
        weight: Font.Weight? = nil
    ) -> Font {
        var font = baseFont(for: role, size: size)
        if let weight {
            font = font.weight(weight)
        }
        return tabular ? font.dishTabular : font
    }

    private static func baseFont(for role: DishTypeRole, size: DishTextSize) -> Font {
        switch (role, size) {
        case (.display, .default): DishTokens.DishFont.display
        case (.display, .large): DishTokens.DishFont.Large.display
        case (.title, .default): DishTokens.DishFont.title
        case (.title, .large): DishTokens.DishFont.Large.title
        case (.title3, .default): DishTokens.DishFont.title3
        case (.title3, .large): DishTokens.DishFont.Large.title3
        case (.heading, .default): DishTokens.DishFont.heading
        case (.heading, .large): DishTokens.DishFont.Large.heading
        case (.body, .default): DishTokens.DishFont.body
        case (.body, .large): DishTokens.DishFont.Large.body
        case (.detail, .default): DishTokens.DishFont.detail
        case (.detail, .large): DishTokens.DishFont.Large.detail
        case (.caption, .default): DishTokens.DishFont.caption
        case (.caption, .large): DishTokens.DishFont.Large.caption
        case (.eyebrow, .default): DishTokens.DishFont.eyebrow
        case (.eyebrow, .large): DishTokens.DishFont.Large.eyebrow
        case (.mono, .default): DishTokens.DishFont.mono
        case (.mono, .large): DishTokens.DishFont.Large.mono
        case (.monoDetail, .default): DishTokens.DishFont.monoDetail
        case (.monoDetail, .large): DishTokens.DishFont.Large.monoDetail
        case (.numeric, .default): DishTokens.DishFont.numeric
        case (.numeric, .large): DishTokens.DishFont.Large.numeric
        case (.tileGlyph, .default): Font.system(size: DishSize.glyphMd)
        case (.tileGlyph, .large): Font.system(size: DishSize.cardTileGlyphLarge)
        }
    }
}

private struct DishScaledFontModifier: ViewModifier {
    @Environment(\.dishTextSize) private var textSize
    let role: DishTypeRole
    let tabular: Bool
    let weight: Font.Weight?

    func body(content: Content) -> some View {
        content.font(DishFont.scaled(role, for: textSize, tabular: tabular, weight: weight))
    }
}

extension View {
    func dishFont(
        _ role: DishTypeRole,
        tabular: Bool = false,
        weight: Font.Weight? = nil
    ) -> some View {
        modifier(DishScaledFontModifier(role: role, tabular: tabular, weight: weight))
    }

    /// Caps single-column reading and form pages to `content-max-reading` (680 pt),
    /// leading-aligned inside the scroll canvas with standard page insets (D-80 Law 5).
    func dishReadingColumn() -> some View {
        frame(maxWidth: DishSize.contentMaxReading, alignment: .leading)
            .padding(DishSpace.page)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Caps multi-column grids to `content-max-grid` (1440 pt), leading-aligned
    /// inside the scroll canvas with standard page insets (D-80 Law 5).
    func dishGridColumn() -> some View {
        frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
            .padding(DishSpace.page)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Caps the 3-stage Setup walk to `setup-column` (600 pt), centered inside
    /// the scroll canvas with standard page insets (D-80 Law 5).
    func dishSetupColumn() -> some View {
        frame(maxWidth: DishSize.setupColumn, alignment: .leading)
            .padding(DishSpace.page)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    /// Observes rendered width without wrapping content in a root `GeometryReader`
    /// on macOS 15+, falling back cleanly on macOS 14 (D-82).
    @ViewBuilder
    func onMeasuredWidthChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        if #available(macOS 15.0, *) {
            onGeometryChange(for: CGFloat.self, of: \.size.width) { _, width in
                action(width)
            }
        } else {
            background(LegacyWidthObserver(onChange: action))
        }
    }
}

private struct LegacyWidthObserver: View {
    let onChange: (CGFloat) -> Void

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { onChange(geo.size.width) }
                .onChange(of: geo.size.width) { _, width in onChange(width) }
        }
    }
}

extension Color {
    /// A colour that follows dark and light appearances with one alpha.
    init(dark: UInt32, light: UInt32, alpha: Double = 1.0) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: alpha)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: Double) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: CGFloat(alpha)
        )
    }
}

/// A tracked, monospaced section eyebrow in the accent colour.
struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .textCase(.uppercase)
            .dishFont(.eyebrow)
            .tracking(DishTokens.DishFont.eyebrowTracking)
            .foregroundColor(DishTheme.primary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The small coloured status dot.
struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: DishSize.statusDot, height: DishSize.statusDot)
    }
}

/// Interactive row / icon / pill button style with explicit hover and press washes.
struct DishWashButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = DishSize.chipRadius

    func makeBody(configuration: Configuration) -> some View {
        DishWashButtonLabel(configuration: configuration, cornerRadius: cornerRadius)
    }
}

private struct DishWashButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(washColor)
            )
            .opacity(isEnabled ? 1.0 : DishMotion.disabledOpacity)
            .animation(.easeInOut(duration: DishMotion.instant), value: configuration.isPressed)
            .animation(.easeInOut(duration: DishMotion.instant), value: hovered)
            .onHover { hovered = $0 }
    }

    private var washColor: Color {
        guard isEnabled else { return .clear }
        if configuration.isPressed {
            return DishTheme.pressedFill
        }
        if hovered {
            return DishTheme.hoverWash
        }
        return .clear
    }
}

/// Interactive content-tile button style for 340 pt Mac cards (D-21, D-53).
struct DishCardButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = DishSize.cardRadius

    func makeBody(configuration: Configuration) -> some View {
        DishCardButtonLabel(configuration: configuration, cornerRadius: cornerRadius)
    }
}

private struct DishCardButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DishTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(washColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeInOut(duration: DishMotion.instant), value: configuration.isPressed)
            .animation(.easeInOut(duration: DishMotion.instant), value: hovered)
            .onHover { hovered = $0 }
    }

    private var washColor: Color {
        guard isEnabled else { return .clear }
        if configuration.isPressed {
            return DishTheme.pressedFill
        }
        if hovered {
            return DishTheme.hoverWash
        }
        return .clear
    }
}

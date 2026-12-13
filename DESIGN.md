# dish-mac — Design tokens

Every design value lives in [Sources/DishTokens/DishTokens.swift](Sources/DishTokens/DishTokens.swift)
(generated verbatim from `dish-design/tokens/dist/apple/DishTokens.swift`) and is exposed
to SwiftUI views through [Sources/Dish/UI/Theme.swift](Sources/Dish/UI/Theme.swift):
the palette as `DishTheme`, the type scale as `DishFont`, the shell's measures
as `DishSize` and the spacing scale as `DishSpace`. A view outside `Theme.swift`
writes no raw colour, derives no colour from a token, and sets no raw font
size; a kit component (`Sources/Dish/UI/Kit`) sets no raw size either.
`Tests/ArchitectureTests/ThemeTokenTests.swift` fails the build on any of
them, and fails it again when a token below is missing from this page.

Palette names follow the Dish 1.0 cross-repo schema (`dish-design` D-2, D-25,
D-53, D-60). When a value changes, regenerate `DishTokens.swift` from
`dish-design` across every Dish client in the same breath.

## Palette (`DishTheme`)

Cyan on deep space in the dark, the Dish 1.0 light palette in the light, and
macOS Increase Contrast variants resolved through `NSColor(name:dynamicProvider:)`
at draw time (`DishColor` in `DishTokens.swift`). A view never asks which
appearance is on: the Theme setting (System, Light, Dark) sets the window's
colour scheme with `preferredColorScheme`, and the tokens follow it.

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.background` | `#080D16` | `#F2F4F8` | Window body |
| `DishTheme.surface` | `#0F1726` | `#FFFFFF` | Cards and rows |
| `DishTheme.surfaceDim` | `#162033` | `#E6EAF2` | Recessed picker rows and icon tiles |
| `DishTheme.primary` | `#4FE3FF` | `#0D748E` | The accent (D-2 light contrast) |
| `DishTheme.primaryDark` | `#2C93AD` | `#095569` | Pressed and disabled accent |
| `DishTheme.onPrimary` | `#060818` | `#FFFFFF` | Text on the accent |
| `DishTheme.onSurface` | `#F0F4FF` | `#0C1430` | Body text |
| `DishTheme.muted` | `#99A8CB` | `#505C78` | Secondary text and resting dots |
| `DishTheme.mutedStrong` | `#B8C5E3` | `#3A4560` | Secondary labels needing higher contrast |
| `DishTheme.outline` | accent @ 18 % | accent @ 18 % | Dividers and outlined chips (Increase Contrast D-60 lifts stroke alpha) |
| `DishTheme.success` | `#22C55E` | `#197B39` | Live, charging, success toasts (D-2) |
| `DishTheme.error` | `#FF6B5C` | `#C0392B` | Errors, a near-empty battery (D-2) |
| `DishTheme.warning` | `#F59E0B` | `#916019` | Warnings, a low battery (D-2) |
| `DishTheme.warningFill` | `#F59E0B` @ 14 % | `#916019` @ 12 % | Recessed warning container tint |
| `DishTheme.cardStroke` | accent @ 12 % | accent @ 12 % | Card borders (`DishColor.outlineSubtle`) |

Fills derived from the palette, named so no view multiplies an alpha itself:

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.hoverWash` | white @ 6 % | `#0C1430` @ 5 % | Hover feedback wash on interactive surfaces |
| `DishTheme.pressedFill` | white @ 12 % | `#0C1430` @ 10 % | Pressed feedback wash on interactive surfaces and outlined buttons |
| `DishTheme.chipFill` | accent @ 14 % | accent @ 12 % | A capability chip whose feature is on; every `StateChip` |
| `DishTheme.errorFill` | error @ 14 % | error @ 12 % | The inline error strip |
| `DishTheme.spinnerTrack` | `#4FE3FF` @ 25 % | `#0D748E` @ 25 % | The spinner's resting ring |
| `DishTheme.barTrack` | `#4FE3FF` @ 22 % | `#0D748E` @ 22 % | The indeterminate bar's track |
| `DishTheme.shadow` | black @ 45 % | `#0C1430` @ 14 % | A toast's drop shadow (`DishShadow.floating`) |
| `DishTheme.railActiveFill` | accent @ 14 % | accent @ 12 % | The rail item of the destination on screen |
| `DishTheme.pillFill` | `#0F2733` | `#E3F3F7` | The shell's live session pill (`DishColor.sessionPillFill`, D-69) |
| `DishTheme.pillText` | `#C2F3FF` | `#094F62` | Foreground text inside the live session pill (`DishColor.sessionPillText`) |
| `DishTheme.micChipLive` | `#FF6B5C` | `#C0392B` | Live microphone mute chip accent |
| `DishTheme.scrim` | black @ 55 % | `#0C1430` @ 45 % | The wash under an in-page overlay |

The one hue beyond the accent, kept for donations (`pulse`):

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.pulse` | `#FF6FB5` | `#B83B77` | The Support Dish call to action and eyebrows (D-2) |

The brand glyphs (`BrandIcon`) use the brand book's colours, not the accent:

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.brandGlyph` | `#8FCFE3` | `#2F7E96` | Glyph fill |
| `DishTheme.brandGlyphOff` | `#8FCFE3` @ 40 % | `#2F7E96` @ 40 % | Glyph fill in the "off" state |
| `DishTheme.brandRuneOff` | `#8FCFE3` @ 45 % | `#2F7E96` @ 45 % | The Bluetooth rune in the "off" state |
| `DishTheme.brandGlyphHighlight` | white @ 55 % | white @ 55 % | Glyph highlight |
| `DishTheme.brandGlyphHighlightOff` | white @ 22 % | white @ 22 % | Glyph highlight in the "off" state |
| `DishTheme.brandSlashCut` | `#0F1620` | `#F2F4F8` | The cut under an "off" slash, matching the window body |

## Type scale (`DishFont`)

Backed by `DishTokens.DishFont` and `DishTokens.DishFont.Large` via the
`\.dishTextSize` environment and `.dishFont(_:)` modifier (D-25, `⌘+` / `⌘−`).

| Token | Default | Large | Role |
|---|---|---|---|
| `DishFont.pinDigit` | 22 semibold monospaced | 26 semibold monospaced | A PIN cell's digit on the pairing card |
| `DishFont.pageTitle` | 20 bold | 24 bold | The shell header's page title |
| `DishFont.title` | 20 bold | 24 bold | A page or notice headline |
| `DishFont.body` | 14 medium | 16 medium | A row's name, a toggle's title |
| `DishFont.icon` | 14 medium | 16 medium | An icon-only button's glyph |
| `DishFont.toastGlyph` | 15 semibold | 18 semibold | A toast's leading glyph |
| `DishFont.toastTitle` | 15 semibold | 18 semibold | A toast's headline |
| `DishFont.railLabel` | 14 medium | 16 medium | A rail item's label |
| `DishFont.railLabelActive` | 15 semibold | 18 semibold | The label of the rail item on screen |
| `DishFont.detail` | 12 regular | 14 regular | Secondary copy, hints, text fields |
| `DishFont.control` | 14 medium | 16 medium | Button labels, the bind picker's row names |
| `DishFont.caption` | 11 regular | 13 regular | A row's second line, a toggle's explanation |
| `DishFont.mono` | 12 monospaced | 14 monospaced | Monospaced metrics, hashes and fingerprints |
| `DishFont.monoDetail` | 11 monospaced | 13 monospaced | Compact monospaced metadata and badges |
| `DishFont.micro` | 11 regular | 13 regular | Chip labels, the battery percentage |
| `DishFont.microRegular` | 11 regular | 13 regular | The battery glyph, the bind picker's detail line |
| `DishFont.monoChip` | 11 monospaced | 13 monospaced | A row's status chip |
| `DishFont.closeGlyph` | 11 bold | 13 bold | The close cross on a banner |
| `DishFont.tileGlyph` | 20 regular | — | Card icon tile glyph at Default text size |
| `DishFont.tileGlyphLarge` | — | 24 regular | Card icon tile glyph at Large text size |

## Measures (`DishSize`)

Window geometry, card geometry, and rail geometry are backed by `DishTokens`
(`DishLayout`, `DishRadius`, `DishSize`, D-40, D-65).

| Token | Value | Role |
|---|---|---|
| `DishSize.railExpanded` | 236 | The labelled rail |
| `DishSize.railCompact` | 52 | The collapsed rail, an icon strip (auto-collapses per D-65) |
| `DishSize.target` | 30 | Minimum interactive button target height |
| `DishSize.railGlyph` | 18 | A rail glyph's cell |
| `DishSize.railItemHeight` | 34 | A rail item's height |
| `DishSize.railAccentBar` | 3 | The bar beside the rail item on screen |
| `DishSize.badge` | 7 | The update dot on the Settings glyph |
| `DishSize.windowDefaultWidth` | 1040 | The window as it first opens (D-65) |
| `DishSize.windowDefaultHeight` | 680 | The window as it first opens (D-65) |
| `DishSize.windowMinWidth` | 900 | The smallest the window goes |
| `DishSize.windowMinHeight` | 620 | The smallest the window goes |
| `DishSize.desktopCardWidth` | 340 | Deterministic desktop card width at every window width (D-40) |
| `DishSize.controllerCardHeightDefault` | 198 | Controller card height at Default text size |
| `DishSize.controllerCardHeightLarge` | 224 | Controller card height at Large text size |
| `DishSize.pcCardHeightDefault` | 138 | PC card height at Default text size |
| `DishSize.pcCardHeightLarge` | 156 | PC card height at Large text size |
| `DishSize.cardTileDefault` | 32 | Card header icon tile side at Default text size |
| `DishSize.cardTileLarge` | 40 | Card header icon tile side at Large text size |
| `DishSize.cardTileGlyphLarge` | 24 | Card header icon tile glyph at Large text size |
| `DishSize.cardLabelColDefault` | 80 | Card fact-row label column width at Default text size |
| `DishSize.cardLabelColLarge` | 92 | Card fact-row label column width at Large text size |
| `DishSize.cardIconButtonDefault` | 40 | Card inline icon action square at Default text size |
| `DishSize.cardIconButtonLarge` | 48 | Card inline icon action square at Large text size |
| `DishSize.cardTargetLarge` | 36 | Card primary button target height at Large text size |
| `DishSize.cardDotLarge` | 10 | Card status dot diameter at Large text size |
| `DishSize.cardFactRowDefault` | 20 | Card fact row height at Default text size |
| `DishSize.cardFactRowLarge` | 24 | Card fact row height at Large text size |
| `DishSize.cardBatteryColDefault` | 60 | Controller card battery column width at Default text size |
| `DishSize.cardBatteryColLarge` | 68 | Controller card battery column width at Large text size |
| `DishSize.wideBreakpoint` | 980 | Two-column layout breakpoint |
| `DishSize.hairline` | 1 | A divider or a kit component's stroke |
| `DishSize.statusDot` | 8 | Standard status indicator dot diameter |
| `DishSize.glyphMd` | 20 | Medium icon glyph size |
| `DishSize.buttonSpinner` | 12 | A spinner inside a button or beside an eyebrow |
| `DishSize.chipRadius` | 8 | A chip's, the pill's and a rail item's corner (`DishRadius.chip`) |
| `DishSize.tileRadius` | 6 | Card icon tile corner (`DishRadius.tile`) |
| `DishSize.cardRadius` | 18 | A card's corner (`DishRadius.card`) |
| `DishSize.slotMeterHeight` | 6 | Adaptive slot-meter track height (D-75) |
| `DishSize.chipDash` | 3 | The dashed outline of a capability the pad lacks |
| `DishSize.overlayWidth` | 380 | The apply overlay's card |
| `DishSize.stepDot` | 8 | A step dot on the welcome and a pip in the setup walk |
| `DishSize.welcomeColumn` | 460 | The welcome's text column |
| `DishSize.welcomeMark` | 64 | The mark on the welcome's first page |
| `DishSize.helpColumn` | 640 | Reading column width for Help, Controller detail, PC detail, and Settings |
| `DishSize.reportTextHeight` | 96 | The report's "What happened" field |
| `DishSize.reportPreviewHeight` | 280 | The report's file preview, scrolled within itself |

## Spacing (`DishSpace`)

| Token | Value | Role |
|---|---|---|
| `DishSpace.s1` | 2 | Micro gap |
| `DishSpace.s2` | 4 | Tight gap |
| `DishSpace.s3` | 6 | Chip / badge gap |
| `DishSpace.s4` | 8 | Compact stack spacing |
| `DishSpace.s5` | 10 | Medium-compact spacing |
| `DishSpace.s6` | 12 | Standard row padding / stack spacing |
| `DishSpace.s8` | 16 | Card content / section item spacing |
| `DishSpace.cardInset` | 16 | Card inner padding |
| `DishSpace.cardGap` | 12 | Gap between cards in a 340 pt grid |
| `DishSpace.sectionGap` | 20 | Gap between page sections |
| `DishSpace.page` | 24 | A page's inset from the content column's edges (`DishSpace.pageInset`) |

## Components

Also in `Theme.swift`:

- `SectionHeader(title:)`, the tracked, upper-cased monospace eyebrow in the accent with `.isHeader` accessibility trait.
- `StatusDot(color:)`, the 8 pt dot beside a glyph.
- `DishWashButtonStyle`, interactive hover/press wash style for row, icon, and pill buttons.
- `DishCardButtonStyle`, interactive card surface style with hover/press wash.
- `DishOutlinedButtonStyle`, the outlined button; disabled drops to `DishMotion.disabledOpacity`.

The shell's own pieces live in `Sources/Dish/UI/Kit` and follow the kit
rules in [docs/UI_CONTRACT.md](docs/UI_CONTRACT.md): `ShellHeader` (with
`StreamingPill`, live session popover, and `MicChip`), `RailItem`,
`HomeControllerCard`, `HomePcCard`, `RovingCardGrid`, `SlotMeterView`,
`EmptyStateCard`, `TwoColumnLayout`, `PairingCard`, `PinCells`, `ScanHeader`
and `StateChip`.

Words are not design values but follow the same rule: a view reads them from
`L10n` ([Sources/Dish/L10n](Sources/Dish/L10n)), never from a
literal, and the derivations between model and view (a chip's text, a dot's
colour, a battery glyph) are pure functions under
[Sources/Dish/UI/Mappers](Sources/Dish/UI/Mappers), tested in `Tests/DishTests`.

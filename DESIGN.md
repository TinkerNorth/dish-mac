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
| `DishTheme.background` | `#060818` | `#F2F4F8` | Window body |
| `DishTheme.surface` | `#0C1027` | `#FFFFFF` | Cards and rows |
| `DishTheme.surfaceDim` | `#131A3A` | `#E7ECF6` | Recessed picker rows and icon tiles |
| `DishTheme.surfaceFloating` | `#131A3A` | `#FFFFFF` | Floating bars, banners, and session chrome (D-82) |
| `DishTheme.pictureGround` | `#000000` | `#000000` | Letterbox ground behind a live PC screen (`DishColor.pictureGround`, D-91, D-94) |
| `DishTheme.primary` | `#4FE3FF` | `#0D748E` | The accent (D-2 light contrast) |
| `DishTheme.primaryDark` | `#2C93AD` | `#0A5E73` | Pressed and disabled accent |
| `DishTheme.onPrimary` | `#060818` | `#FFFFFF` | Text on the accent |
| `DishTheme.primaryFill` | accent @ 14 % | accent @ 14 % | Selected Play app tiles and selected PC detail app rows (`DishColor.primaryFill`, D-91) |
| `DishTheme.onPrimaryFill` | `#4FE3FF` | `#0A5E73` | Foreground text and glyphs on `primaryFill` (`DishColor.onPrimaryFill`, D-91) |
| `DishTheme.onSurface` | `#E6ECFF` | `#0C1430` | Body text |
| `DishTheme.muted` | `#93A0C8` | `#5A6680` | Secondary text and resting dots |
| `DishTheme.mutedStrong` | `#A4AFD3` | `#4B566E` | Secondary labels needing higher contrast (`DishColor.mutedStrong`, D-105) |
| `DishTheme.disabled` | `#6C7799` | `#8A93A6` | Disabled borders under Increase Contrast (`DishColor.disabled`, D-60, D-91) |
| `DishTheme.outline` | accent @ 18 % | accent @ 20 % | Dividers and outlined chips (Increase Contrast D-60 lifts stroke alpha) |
| `DishTheme.outlineStrong` | `#6C7799` | `#7E889D` | Interactive card borders and resting selection strokes |
| `DishTheme.success` | `#22C55E` | `#197B39` | Live, charging, success toasts (D-2) |
| `DishTheme.error` | `#FF6B5C` | `#C0392B` | Errors, a near-empty battery (D-2) |
| `DishTheme.warning` | `#F59E0B` | `#916019` | Warnings, a low battery (D-2) |
| `DishTheme.warningFill` | `#F59E0B` @ 16 % | `#916019` @ 16 % | Recessed warning container tint |
| `DishTheme.cardStroke` | accent @ 12 % | accent @ 12 % | Card borders (`DishColor.outlineSubtle`) |

Fills derived from the palette, named so no view multiplies an alpha itself:

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.hoverWash` | `#E6ECFF` @ 8 % | `#0C1430` @ 8 % | Hover feedback wash on interactive surfaces |
| `DishTheme.pressedFill` | `#E6ECFF` @ 12 % | `#0C1430` @ 12 % | Pressed feedback wash on interactive surfaces and outlined buttons |
| `DishTheme.chipFill` | accent @ 14 % | accent @ 14 % | A capability chip whose feature is on; every `StateChip` |
| `DishTheme.errorFill` | error @ 16 % | error @ 16 % | The inline error strip |
| `DishTheme.spinnerTrack` | `#4FE3FF` @ 25 % | `#0D748E` @ 25 % | The spinner's resting ring |
| `DishTheme.barTrack` | `#4FE3FF` @ 22 % | `#0D748E` @ 22 % | The indeterminate bar's track |
| `DishTheme.shadow` | black @ 32 % | `#0C1430` @ 16 % | A toast's drop shadow (`DishShadow.floating`) |
| `DishTheme.railActiveFill` | accent @ 14 % | accent @ 14 % | The rail item of the destination on screen |
| `DishTheme.pillFill` | `#22C55E` @ 16 % | `#197B39` @ 16 % | The shell's live session pill (`DishColor.sessionPillFill`, D-69) |
| `DishTheme.pillText` | `#E6ECFF` | `#0C1430` | Foreground text inside the live session pill (`DishColor.sessionPillText`) |
| `DishTheme.micChipLive` | `#FF6B5C` | `#9C271B` | Live microphone mute chip accent |
| `DishTheme.scrim` | `#060818` @ 80 % | `#060818` @ 56 % | The wash under an in-page overlay |
| `DishTheme.playOverlayScrim` | `#000000` @ 68 % | `#000000` @ 68 % | Soft edge gradient scrim behind the on-demand Play command overlay (`DishColor.playOverlayScrim`, D-96) |
| `DishTheme.playPillSurface` | `#0C1027` @ 92 % | `#0C1027` @ 92 % | Theme-invariant dark-cinema Play pill & banner fill (`DishPlayPillColors.surface`, D-110; 98 % under Increase Contrast) |
| `DishTheme.playPillText` | `#E6ECFF` | `#E6ECFF` | Theme-invariant primary light ink inside dark-cinema Play pills (`DishPlayPillColors.text`, D-110) |
| `DishTheme.playPillMuted` | `#93A0C8` | `#93A0C8` | Theme-invariant secondary muted ink inside dark-cinema Play pills (`DishPlayPillColors.muted`, D-110; `#E6ECFF` under Increase Contrast) |
| `DishTheme.playPillBorder` | `#6C7799` | `#6C7799` | Theme-invariant border stroke around dark-cinema Play pills (`DishPlayPillColors.border`, D-110; `#E6ECFF` under Increase Contrast) |
| `DishTheme.artScrim` | `#060818` @ 80 % | `#060818` @ 80 % | Artwork legibility scrim over box art and hero banners (`DishColor.artScrim`, D-104) |
| `DishTheme.artOnScrim` | `#E6ECFF` | `#E6ECFF` | Invariant light ink drawn over `artScrim` in dark and light themes (`DishColor.artOnScrim`, D-104) |
| `DishTheme.telemetryHudFill` | `#060818` @ 92 % | `#060818` @ 92 % | Opt-in live Play telemetry HUD high-contrast dark capsule surface (`DishColor.telemetryHudScrim`, D-96, D-105) |
| `DishTheme.telemetryHudBorder` | `#6C7799` | `#6C7799` | Invariant border around the live Play telemetry HUD dark capsule (`DishColor.telemetryHudBorder`, D-96, D-105) |
| `DishTheme.telemetryHudText` | `#E6ECFF` | `#E6ECFF` | Primary invariant light ink inside the live Play telemetry HUD (`DishColor.telemetryHudText`, D-105) |
| `DishTheme.telemetryHudMuted` | `#93A0C8` | `#93A0C8` | Secondary invariant muted ink inside the live Play telemetry HUD (`DishColor.telemetryHudMuted`, D-105) |

Deterministic 8-stop dark-cinema fallback art gradients are exposed via `DishTheme.fallbackGradient(index:)`, backed directly by `DishFallbackPalette.stops` (`DishTokens.swift`, D-104, D-108) and keyed by unsigned 64-bit ASCII-lowercase FNV-1a (`AppFallbackPalette.paletteIndex(for:)`). Under macOS Increase Contrast, fallback surfaces suppress gradients to solid `DishTheme.surface` with a crisp `DishTheme.outlineStrong` border.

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
`\.dishTextSize` environment, `DishFont.scaled(_:for:tabular:weight:)`, and the
`.dishFont(_:tabular:weight:)` view modifier (D-25, `⌘+` / `⌘−`). Every view
uses `.dishFont(_:)` so all roles scale cleanly in `Large` mode without static
non-scaling font tokens.

| Role (`DishTypeRole`) | Default | Large | Use |
|---|---|---|---|
| `.display` | `title` bold | `largeTitle` bold | Hero display headings |
| `.title` | `title2` semibold | `title` semibold | Page titles and notice headlines |
| `.title3` | `title3` semibold | `title2` semibold | Card names and empty-state titles |
| `.heading` | `headline` | `title3` bold | Active rail labels, toast titles, subheadings |
| `.body` | `body` | `title3` | Row names, control labels, icon glyphs |
| `.detail` | `callout` | `body` | Secondary copy, hints, text fields, fact values |
| `.caption` | `subheadline` | `callout` | Row descriptions, chips, labels, close glyphs |
| `.eyebrow` | `caption` mono semibold | `subheadline` mono semibold | Uppercase tracked section headers |
| `.mono` | `callout` mono | `body` mono | Telemetry footer, logs, hashes, transcripts |
| `.monoDetail` | `subheadline` mono | `callout` mono | Compact monospaced metadata, addresses, chips |
| `.numeric` | `title` mono semibold tabular | `largeTitle` mono semibold tabular | PIN cell digits |
| `.tileGlyph` | 20 pt | 24 pt | Card icon tile glyph |

## Measures (`DishSize`)

Window geometry, card geometry, ultrawide bounds, and rail geometry are backed by
`DishTokens` (`DishLayout`, `DishRadius`, `DishSize`, D-40, D-65, D-80).

| Token | Value | Role |
|---|---|---|
| `DishSize.railExpanded` | 236 | The labelled rail |
| `DishSize.railCompact` | 52 | The collapsed rail, an icon strip (auto-collapses monotonically per D-65, D-80) |
| `DishSize.target` | 32 | Minimum interactive button target height (`DishTokens.DishSize.target`) |
| `DishSize.railGlyph` | 18 | A rail glyph's cell |
| `DishSize.railItemHeight` | 34 | Minimum rail item height |
| `DishSize.railAccentBar` | 3 | The bar beside the rail item on screen |
| `DishSize.badge` | 7 | The update dot on the Settings glyph |
| `DishSize.windowDefaultWidth` | 1040 | The window as it first opens (D-65, D-80) |
| `DishSize.windowDefaultHeight` | 660 | Default launch height, clamped to `availableScreenHeight - 24` (D-80) |
| `DishSize.windowMinWidth` | 640 | Resilient minimum window width for half-screen laptop tiling (D-80) |
| `DishSize.windowMinHeight` | 560 | Resilient minimum window height (D-80) |
| `DishSize.desktopCardWidth` | 340 | Deterministic desktop card width at every window width (D-40) |
| `DishSize.contentMaxReading` | 680 | Canonical single-column reading and form column cap (D-80 Law 5) |
| `DishSize.contentMaxGrid` | 1440 | Ultrawide max canvas cap for multi-column grids and 2-column Settings (D-80 Law 5) |
| `DishSize.setupColumn` | 600 | Centered readable column for the 3-stage Setup walk (D-80 Law 5) |
| `DishSize.sheetMaxWidth` | 560 | Modal overlay and popover maximum width cap (D-80 Law 4) |
| `DishSize.desktopInspectorWidth` | 340 | Trailing non-sheet Inspector width for per-game detail & settings (`DishLayout.desktopInspectorWidth`, D-103, D-104) |
| `DishSize.posterCardMinWidth` | 156 | Minimum column width for 2:3 game poster cards in Library (`DishLayout.posterCardMinWidth`, D-104) |
| `DishSize.posterCardMaxWidth` | 220 | Maximum column width for 2:3 game poster cards in Library (D-104) |
| `DishSize.launcherTileWidth` | 240 | Pinned 16:9 launcher tile width in Library (D-104) |
| `DishSize.launcherTileMaxWidth` | 320 | Maximum adaptive column width for 16:9 launcher tiles in Library (D-104) |
| `DishSize.launcherTileHeight` | 135 | Pinned 16:9 launcher tile height in Library (D-104) |
| `DishSize.heroBannerHeight` | 190 | 16:9 hero banner height inside the 340 px Game Detail Inspector (D-104) |
| `DishSize.posterBadgeRadius` | 4 | Compact corner badge radius inside poster cards (D-104) |
| `DishSize.bindingCardHeightDefault` | 218 | Fixed binding card height at Default text size (D-89) |
| `DishSize.bindingCardHeightLarge` | 250 | Fixed binding card height at Large text size (D-89) |
| `DishSize.controllerCardHeightDefault` | 178 | Fixed controller card height at Default text size (D-88) |
| `DishSize.controllerCardHeightLarge` | 202 | Fixed controller card height at Large text size (D-88) |
| `DishSize.pcCardHeightDefault` | 138 | Minimum PC card height at Default text size |
| `DishSize.pcCardHeightLarge` | 154 | Minimum PC card height at Large text size |
| `DishSize.playCardHeightDefault` | 174 | Minimum Play card height at Default text size (D-91, mac.md) |
| `DishSize.playCardHeightLarge` | 190 | Minimum Play card height at Large text size (D-91, mac.md) |
| `DishSize.playAppTileHeightDefault` | 70 | Play card 2-line app tile height at Default text size (D-91, mac.md) |
| `DishSize.playAppTileHeightLarge` | 78 | Play card 2-line app tile height at Large text size (D-91, mac.md) |
| `DishSize.playSelectedBarWidth` | 16 | Play app tile selected foot bar width and PC detail leading bar height (D-91) |
| `DishSize.playSelectedBarHeight` | 3 | Play app tile selected foot bar height and PC detail leading bar width (D-91) |
| `DishSize.playSelectedBarInset` | 3 | Play app tile selected foot bar inset from tile bottom edge (D-91) |
| `DishSize.playSoundActiveBorder` | 2 | Active `Sound here` icon button primary edge width (D-91) |
| `DishSize.playBarRadius` | 2 | Selected Play indicator bar corner radius (`DishRadius.bar`) |
| `DishSize.playPillRadius` | 999 | Floating Play pill capsule corner radius (`DishRadius.pill`, D-94) |
| `DishSize.playWindowDefaultWidth` | 1280 | Dedicated Play window default width before 85% screen clamp (D-94) |
| `DishSize.playWindowDefaultHeight` | 720 | Dedicated Play window default height before 85% screen clamp (D-94) |
| `DishSize.playWindowMinWidth` | 480 | Dedicated Play window minimum width (D-94) |
| `DishSize.playWindowMinHeight` | 270 | Dedicated Play window minimum height (D-94) |
| `DishSize.playPillTopInset` | 16 | Floating Play status banner and overlay inset from Play window edge (D-94, D-96) |
| `DishSize.playPillHeight` | 36 | Transient Play status banner height (D-94, D-96) |
| `DishSize.playOverlayScrimHeight` | 96 | Soft top and bottom edge gradient scrim height behind the Play command overlay (D-96) |
| `DishSize.playTelemetryClearance` | 48 | Extra top offset shifting the live Play telemetry HUD cleanly below the command overlay title bar (D-96) |
| `DishSize.cardTileDefault` | 32 | Card header icon tile side at Default text size |
| `DishSize.cardTileLarge` | 40 | Card header icon tile side at Large text size |
| `DishSize.cardTileGlyphLarge` | 24 | Card header icon tile glyph at Large text size |
| `DishSize.cardLabelColDefault` | 80 | Card fact-row label column width at Default text size |
| `DishSize.cardLabelColLarge` | 92 | Card fact-row label column width at Large text size |
| `DishSize.cardActionButtonDefault` | 28 | Card action push-button visual height at Default text size |
| `DishSize.cardFixButtonDefault` | 24 | Card status-line fix button visual height at Default text size |
| `DishSize.cardFixButtonLarge` | 28 | Card status-line fix button visual height at Large text size |
| `DishSize.cardTargetLarge` | 36 | Card primary button target height at Large text size |
| `DishSize.cardDotLarge` | 10 | Card status dot diameter at Large text size |
| `DishSize.cardStatusMarkDefault` | 14 | Card status-line mark glyph size at Default text size |
| `DishSize.cardStatusMarkLarge` | 16 | Card status-line mark glyph size at Large text size |
| `DishSize.cardSupportsGlyphDefault` | 13 | Controller card Supports strip glyph size at Default text size |
| `DishSize.cardSupportsGlyphLarge` | 16 | Controller card Supports strip glyph size at Large text size |
| `DishSize.cardFactRowDefault` | 20 | Minimum card fact row height at Default text size |
| `DishSize.cardFactRowLarge` | 24 | Minimum card fact row height at Large text size |
| `DishSize.cardBatteryColDefault` | 60 | Controller card battery column min width at Default text size |
| `DishSize.cardBatteryColLarge` | 68 | Controller card battery column min width at Large text size |
| `DishSize.wideBreakpoint` | 1040 | Two-column Settings content-pane breakpoint (D-80 Law 5) |
| `DishSize.bindingTwoColumnBreakpoint` | 720 | Two-column BindingEditor content-pane breakpoint (D-80 Law 5) |
| `DishSize.hairline` | 1 | A divider or a kit component's stroke |
| `DishSize.selectedStroke` | 1.5 | Active selection border stroke on interactive picker rows (D-82) |
| `DishSize.statusDot` | 8 | Standard status indicator dot diameter |
| `DishSize.glyphMd` | 20 | Medium icon glyph size |
| `DishSize.buttonSpinner` | 12 | A spinner inside a button or beside an eyebrow |
| `DishSize.chipRadius` | 6 | A chip's, the pill's and a rail item's corner (`DishRadius.chip`) |
| `DishSize.controlRadius` | 6 | Native push-button control corner (`DishRadius.control`, D-84) |
| `DishSize.tileRadius` | 6 | Card icon tile corner (`DishRadius.tile`) |
| `DishSize.cardRadius` | 18 | A card's corner (`DishRadius.card`) |
| `DishSize.floatingRadius` | 24 | Floating bottom bar and toast corner (`DishRadius.floating`, D-82) |
| `DishSize.floatingBarMaxWidth` | 520 | Floating bottom bar and toast maximum width (`DishLayout.floatingBarMaxWidth`, D-82) |
| `DishSize.floatingClearance` | 88 | Comfortable bottom scroll inset below final content so floating chrome never clips |
| `DishSize.slotMeterHeight` | 6 | Adaptive slot-meter track height (D-75) |
| `DishSize.chipDash` | 3 | The dashed outline of a capability the pad lacks |
| `DishSize.overlayWidth` | 380 | Minimum width of in-page overlays and the live-session popover |
| `DishSize.stepDot` | 8 | A step dot on the welcome and a pip in the setup walk |
| `DishSize.welcomeColumn` | 460 | The welcome's text column |
| `DishSize.welcomeMark` | 64 | The mark on the welcome's first page |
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

Interactive push buttons use native AppKit `.bordered` and `.borderedProminent` with `DishSize.controlRadius` (D-84).

The shell's own pieces live in `Sources/Dish/UI/Kit` and follow the kit
rules in [docs/UI_CONTRACT.md](docs/UI_CONTRACT.md): `ShellHeader` (with
`StreamingPill`, live session popover, and `MicChip`), `RailItem`,
`HomeBindingCard`, `HomeControllerCard`, `HomePcCard`, `RovingCardGrid`, `SlotMeterView`,
`EmptyStateCard`, `TwoColumnLayout`, `PairingCard`, `PinCells`, `ScanHeader`
and `StateChip`.

Words are not design values but follow the same rule: a view reads them from
`L10n` ([Sources/Dish/L10n](Sources/Dish/L10n)), never from a
literal, and the derivations between model and view (a chip's text, a dot's
colour, a battery glyph) are pure functions under
[Sources/Dish/UI/Mappers](Sources/Dish/UI/Mappers), tested in `Tests/DishTests`.

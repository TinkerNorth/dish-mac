// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Builds the non-sheet 340 px trailing Game Detail & Per-Game Settings Inspector (D-103, D-104).
func buildGameInspector(
    _ app: ScreenApp,
    inputs: AppLibraryInputs,
    multiSource: Bool,
    words: L10n
) -> GameInspectorState {
    let name = displayAppName(app, words: words)
    let isRunning = app.running && app.kind != .desktop
    let appOverride = inputs.appStreamOverrides[app.id] ?? StreamSettingsOverride()
    let parent = StreamSettingsCascade.effectiveParent(
        global: inputs.globalStreamSettings,
        pc: inputs.pcStreamOverride
    )
    let subtitleParts: [String] = [normalizedSource(app.source), app.releaseYear.map(String.init)].compactMap(\.self)
    return GameInspectorState(
        id: app.id,
        name: name,
        monogram: appMonogram(from: name),
        symbolName: playAppSymbolName(app.kind),
        heroRequest: inspectorHeroRequest(app: app, connectionId: inputs.connectionId),
        logoRequest: inspectorLogoRequest(app: app, connectionId: inputs.connectionId),
        subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
        badges: cornerBadges(
            app: app,
            isRunning: isRunning,
            hasCustom: !appOverride.isEmpty,
            multiSource: multiSource,
            words: words
        ),
        playTitle: words.play,
        closeAppTitle: words.closeApp,
        closeConfirm: makeCloseConfirm(app: app, name: name, words: words),
        forceCloseTitle: words.forceClose,
        forceCloseConfirm: makeForceCloseConfirm(
            app: app,
            name: name,
            stillRunningAppId: inputs.stillRunningAppId,
            words: words
        ),
        closeInspectorHelp: words.closeInspectorHelp,
        metadataRows: buildInspectorMetadataRows(app: app, locale: inputs.locale, now: inputs.now, words: words),
        streamSettings: streamSettingsOverrideVisual(
            override: appOverride,
            parent: parent,
            displayMetrics: inputs.displayMetrics,
            gate: inputs.hostCapabilities,
            sectionTitle: words.gameSettingsTitle,
            words: words
        )
    )
}

private func inspectorHeroRequest(app: ScreenApp, connectionId: String) -> AppArtworkRequest? {
    let variant: ScreenAppArtVariant? = if app.hasArt(for: .hero) {
        .hero
    } else if app.hasArt(for: .cover) {
        .cover
    } else {
        nil
    }
    return variant.map { selected in
        AppArtworkRequest(
            connectionId: connectionId,
            appId: app.id,
            variant: selected,
            etag: app.etag(for: selected),
            maxPixelSize: 680
        )
    }
}

private func inspectorLogoRequest(app: ScreenApp, connectionId: String) -> AppArtworkRequest? {
    guard app.hasArt(for: .logo) else { return nil }
    return AppArtworkRequest(
        connectionId: connectionId,
        appId: app.id,
        variant: .logo,
        etag: app.etag(for: .logo),
        maxPixelSize: 480
    )
}

private func buildInspectorMetadataRows(
    app: ScreenApp,
    locale: Locale,
    now: Date,
    words: L10n
) -> [GameInspectorMetadataRow] {
    var rows: [GameInspectorMetadataRow] = []
    if let lastPlayed = app.lastPlayed, lastPlayed > 0 {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        let playedDate = Date(timeIntervalSince1970: TimeInterval(lastPlayed))
        rows.append(GameInspectorMetadataRow(
            id: "lastPlayed",
            label: words.lastPlayedLabel,
            value: formatter.localizedString(for: playedDate, relativeTo: now)
        ))
    }
    if let minutes = app.playtimeMinutes, minutes > 0 {
        let value = minutes >= 60 ? words.nHours(minutes / 60) : words.nMinutes(minutes)
        rows.append(GameInspectorMetadataRow(id: "playtime", label: words.playtimeLabel, value: value))
    }
    if let year = app.releaseYear {
        rows.append(GameInspectorMetadataRow(id: "year", label: words.releaseYearLabel, value: String(year)))
    }
    if !app.genres.isEmpty {
        rows.append(GameInspectorMetadataRow(id: "genres", label: words.genresLabel, value: app.genres.joined(separator: ", ")))
    }
    if let bytes = app.sizeOnDiskBytes, bytes > 0 {
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        rows.append(GameInspectorMetadataRow(id: "size", label: words.installSizeLabel, value: formatted))
    }
    if let source = normalizedSource(app.source) {
        rows.append(GameInspectorMetadataRow(id: "source", label: words.sourceLabel, value: source))
    }
    return rows
}

func cornerBadges(
    app: ScreenApp,
    isRunning: Bool,
    hasCustom: Bool,
    multiSource: Bool,
    words: L10n
) -> [AppLibraryCornerBadge] {
    var badges: [AppLibraryCornerBadge] = []
    if isRunning {
        badges.append(AppLibraryCornerBadge(
            id: "running",
            text: words.running,
            foreground: DishTheme.artOnScrim,
            fill: DishTheme.artScrim,
            showsGreenDot: true
        ))
    }
    if hasCustom {
        badges.append(AppLibraryCornerBadge(
            id: "custom",
            text: words.customBadge,
            foreground: DishTheme.onPrimaryFill,
            fill: DishTheme.primaryFill,
            showsGreenDot: false
        ))
    }
    if app.hdrSupported {
        badges.append(AppLibraryCornerBadge(
            id: "hdr",
            text: words.hdrLabel,
            foreground: DishTheme.artOnScrim,
            fill: DishTheme.artScrim,
            showsGreenDot: false
        ))
    }
    if multiSource, let source = normalizedSource(app.source) {
        badges.append(AppLibraryCornerBadge(
            id: "source",
            text: source,
            foreground: DishTheme.artOnScrim,
            fill: DishTheme.artScrim,
            showsGreenDot: false
        ))
    }
    return Array(badges.prefix(2))
}

func makeCloseConfirm(app: ScreenApp, name: String, words: L10n) -> PcDetailCloseAppConfirmation? {
    guard app.running, app.kind != .desktop else { return nil }
    return PcDetailCloseAppConfirmation(
        appId: app.id,
        appName: name,
        title: words.closeAppTitle(name),
        message: paragraph(words.closeAppMessage, words.closeCurrentAppStopsPicture),
        confirm: words.closeApp,
        cancel: words.cancel
    )
}

func makeForceCloseConfirm(
    app: ScreenApp,
    name: String,
    stillRunningAppId: String?,
    words: L10n
) -> PcDetailCloseAppConfirmation? {
    guard app.kind != .desktop, stillRunningAppId == app.id else { return nil }
    return PcDetailCloseAppConfirmation(
        appId: app.id,
        appName: name,
        title: words.forceCloseAppTitle(name),
        message: words.forceCloseAppMessage(name),
        confirm: words.forceClose,
        cancel: words.cancel
    )
}

func displayAppName(_ app: ScreenApp, words: L10n) -> String {
    app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
}

/// Deterministic 1-2 character uppercase monogram for typographic fallback posters (D-104).
func appMonogram(from name: String) -> String {
    AppFallbackPalette.monogram(for: name)
}

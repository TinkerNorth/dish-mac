// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Rich offline Game Library page (D-104) with 16:9 pinned launchers, adaptive
/// 2:3 portrait game posters inside `RovingCardGrid`, per-tile off-main artwork,
/// search + filter chips + deterministic sort, and non-sheet 340 px trailing
/// `.inspector(isPresented:)` panel for metadata & D-103 per-game settings.
struct AppLibraryPage: View {

    @Environment(LibraryStore.self) private var library
    @Environment(ConnectionsStore.self) private var connections
    @Environment(PlaySessionStore.self) private var playSession
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.locale) private var locale
    let connectionId: String

    @State private var searchQuery = ""
    @State private var selectedFilter: AppLibraryFilter = .all
    @State private var selectedSort: AppLibrarySort = .defaultOrder
    @State private var inspectedAppId: String?
    @State private var focusedAppId: String?
    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @State private var pendingForceClose: PcDetailCloseAppConfirmation?

    private let words = L10n.app

    private var state: AppLibraryPageState {
        appLibraryPageState(
            AppLibraryInputs(
                connectionId: connectionId,
                connections: connections.connections,
                libraryAppsByPc: library.appsByConnection,
                snapshots: playSession.snapshots,
                moonlightAppsByPc: connections.facts.moonlight.apps,
                searchQuery: searchQuery,
                selectedFilter: selectedFilter,
                selectedSort: selectedSort,
                inspectedAppId: inspectedAppId,
                scanningConnectionIds: library.scanningConnectionIds,
                globalStreamSettings: settingsStore.preferences.globalStreamSettings,
                pcStreamOverride: connections.pcStreamOverride(for: connectionId),
                appStreamOverrides: library.appStreamOverrides(for: connectionId),
                hostCapabilities: connections.hostCapabilityGate(for: connectionId),
                displayMetrics: settingsStore.displayMetrics,
                locale: locale
            ),
            words: words
        )
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { inspectedAppId != nil },
            set: { presented in
                if !presented {
                    inspectedAppId = nil
                }
            }
        )
    }

    private var closeDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingClose != nil },
            set: { presented in
                if !presented {
                    pendingClose = nil
                }
            }
        )
    }

    private var forceCloseDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingForceClose != nil },
            set: { presented in
                if !presented {
                    pendingForceClose = nil
                }
            }
        )
    }

    var body: some View {
        let current = state
        AppLibraryPageContent(
            state: current,
            searchQuery: $searchQuery,
            selectedFilter: $selectedFilter,
            selectedSort: $selectedSort,
            focusedAppId: $focusedAppId,
            onRefresh: { library.loadAppLibrary(connectionId: connectionId, forceRefresh: true) },
            onClearFilters: clearFilters,
            onPlay: { playSession.playApp(connectionId: connectionId, appId: $0) },
            onInspect: { inspectedAppId = $0 },
            onCommand: { command, tile in runTileCommand(command, tile: tile) }
        )
        .focusedSceneValue(\.focusedCardTarget, focusedTarget(in: current))
        .inspector(isPresented: inspectorPresented) {
            if let detail = current.inspector {
                GameInspectorView(
                    state: detail,
                    onPlay: { playSession.playApp(connectionId: connectionId, appId: detail.id) },
                    onRequestCloseApp: { pendingClose = $0 },
                    onRequestForceCloseApp: { pendingForceClose = $0 },
                    onChangeSettings: { override in
                        library.setAppStreamOverride(override, for: connectionId, appId: detail.id)
                    },
                    onResetSettings: {
                        library.resetAppStreamOverride(for: connectionId, appId: detail.id)
                    },
                    onDismiss: { inspectedAppId = nil }
                )
                .inspectorColumnWidth(DishSize.desktopInspectorWidth)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingClose),
            isPresented: closeDialogPresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingClose {
                Button(confirm.cancel, role: .cancel) { pendingClose = nil }
                Button(confirm.confirm, role: .destructive) {
                    pendingClose = nil
                    playSession.closeApp(connectionId: connectionId, appId: confirm.appId, appName: confirm.appName)
                }
            }
        } message: {
            if let confirm = pendingClose {
                Text(confirm.message)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingForceClose),
            isPresented: forceCloseDialogPresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingForceClose {
                Button(confirm.cancel, role: .cancel) { pendingForceClose = nil }
                Button(confirm.confirm, role: .destructive) {
                    pendingForceClose = nil
                    playSession.forceCloseApp(connectionId: connectionId, appId: confirm.appId, appName: confirm.appName)
                }
            }
        } message: {
            if let confirm = pendingForceClose {
                Text(confirm.message)
            }
        }
        .onAppear {
            library.loadAppLibrary(connectionId: connectionId)
        }
        .onExitCommand {
            if inspectedAppId != nil {
                inspectedAppId = nil
            }
        }
    }

    private func clearFilters() {
        searchQuery = ""
        selectedFilter = .all
    }

    private func focusedTarget(in current: AppLibraryPageState) -> FocusedCardTarget? {
        guard let id = focusedAppId else { return nil }
        let allTiles = current.launchers + current.games
        guard let tile = allTiles.first(where: { $0.id == id }) else { return nil }
        return FocusedCardTarget(
            id: tile.id,
            kind: .libraryApp,
            groups: libraryAppCommandGroups(tile.commandSpec, words: words),
            canOpen: true,
            copyableText: tile.name
        ) { command in
            runTileCommand(command, tile: tile)
        }
    }

    private func runTileCommand(_ command: CardCommandKind, tile: AppLibraryTileState) {
        switch command {
        case .playApp, .open:
            playSession.playApp(connectionId: connectionId, appId: tile.id)
        case .gameSettings:
            inspectedAppId = tile.id
        case .resetGameSettings:
            library.resetAppStreamOverride(for: connectionId, appId: tile.id)
        case .closeApp:
            if let confirm = tile.closeConfirm {
                pendingClose = confirm
            }
        case .forceCloseApp:
            if let confirm = tile.forceCloseConfirm {
                pendingForceClose = confirm
            }
        default:
            break
        }
    }
}

private struct AppLibraryPageContent: View {
    let state: AppLibraryPageState
    @Binding var searchQuery: String
    @Binding var selectedFilter: AppLibraryFilter
    @Binding var selectedSort: AppLibrarySort
    @Binding var focusedAppId: String?
    let onRefresh: () -> Void
    let onClearFilters: () -> Void
    let onPlay: (String) -> Void
    let onInspect: (String) -> Void
    let onCommand: (CardCommandKind, AppLibraryTileState) -> Void

    private let words = L10n.app

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                controlsHeader
                if let empty = state.emptyTitle {
                    emptyLibraryView(title: empty)
                } else {
                    if !state.launchers.isEmpty {
                        launchersSection
                    }
                    if !state.games.isEmpty {
                        gamesSection
                    }
                }
            }
            .dishGridColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
        .searchable(text: $searchQuery, placement: .toolbar, prompt: state.searchPrompt)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onRefresh) {
                    HStack(spacing: DishSpace.s2) {
                        if state.isScanning {
                            DishSpinner(size: DishSize.buttonSpinner)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(state.refreshTitle)
                            .dishFont(.detail)
                    }
                }
                .disabled(state.isScanning)
                .help(state.refreshTitle)
            }
        }
    }

    private var controlsHeader: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(alignment: .center, spacing: DishSpace.s4) {
                Text(state.pcName)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Text(state.countSummary)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                if let scanning = state.scanningText {
                    HStack(spacing: DishSpace.s2) {
                        DishSpinner(size: DishSize.buttonSpinner)
                        Text(scanning)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                    }
                }
                Spacer(minLength: DishSpace.s4)
                Picker(state.sortLabel, selection: $selectedSort) {
                    ForEach(state.sortOptions) { option in
                        Text(option.title).tag(option.sort)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            FlowLayout(spacing: DishSpace.s2) {
                ForEach(state.filterChips) { chip in
                    Button {
                        selectedFilter = chip.filter
                    } label: {
                        Text(chip.title)
                            .dishFont(.caption)
                            .foregroundColor(chip.foreground)
                            .padding(.horizontal, DishSpace.s4)
                            .padding(.vertical, DishSpace.s2)
                            .background(
                                RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous)
                                    .fill(chip.fill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous)
                                    .strokeBorder(chip.stroke, lineWidth: DishSize.hairline)
                            )
                    }
                    .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.chipRadius))
                }
            }
        }
    }

    private func emptyLibraryView(title: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            EmptyStateCard(title: title, message: state.pcName)
            if state.hasActiveFilters {
                Button(state.clearFiltersTitle, action: onClearFilters)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private var launchersSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.launchersTitle)
            RovingCardGrid(
                items: state.launchers,
                rotorTitle: state.launchersTitle,
                itemName: \.name,
                rotorLabel: \.accessibilityLabel,
                adaptiveRange: DishSize.launcherTileWidth ... DishSize.launcherTileMaxWidth,
                onOpen: { onPlay($0.id) },
                onFocusChange: { focusedAppId = $0 },
                card: { tile, isCurrent in
                    let groups = libraryAppCommandGroups(tile.commandSpec, words: words)
                    AppLibraryLauncherCardView(
                        tile: tile,
                        isCurrent: isCurrent,
                        onPlay: { onPlay(tile.id) },
                        onInspect: { onInspect(tile.id) }
                    )
                    .cardCommands(groups) { command in
                        onCommand(command, tile)
                    }
                }
            )
        }
    }

    private var gamesSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.gamesTitle)
            RovingCardGrid(
                items: state.games,
                rotorTitle: state.gamesTitle,
                itemName: \.name,
                rotorLabel: \.accessibilityLabel,
                adaptiveRange: DishSize.posterCardMinWidth ... DishSize.posterCardMaxWidth,
                onOpen: { onPlay($0.id) },
                onFocusChange: { focusedAppId = $0 },
                card: { tile, isCurrent in
                    let groups = libraryAppCommandGroups(tile.commandSpec, words: words)
                    AppLibraryPosterCardView(
                        tile: tile,
                        isCurrent: isCurrent,
                        onPlay: { onPlay(tile.id) },
                        onInspect: { onInspect(tile.id) }
                    )
                    .cardCommands(groups) { command in
                        onCommand(command, tile)
                    }
                }
            )
        }
    }
}

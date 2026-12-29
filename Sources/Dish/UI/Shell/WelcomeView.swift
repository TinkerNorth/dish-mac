// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Two-page multi-protocol first-run Welcome over the whole window (never a sheet):
/// Page 0 introduces streaming & controllers across Satellite, Sunshine, Apollo, Wolf,
/// and Punktfunk; Page 1 mounts the live D-102 `FastTrackOnboardingView` allowing
/// 1-click Play/Pair even with 0 controllers attached.
struct WelcomeView: View {

    @Environment(ConnectionsStore.self) var connections
    @Environment(ControllersStore.self) var controllers
    @Environment(PlaySessionStore.self) var playSession
    @Environment(NavigationStore.self) var navigation
    @Environment(\.openURL) private var openURL
    @State private var page = 0

    private let words = L10n.app

    private var state: WelcomeState {
        welcomeState(page: page, words: words)
    }

    private var fastTrackVisual: FastTrackOnboardingVisual {
        fastTrackOnboardingVisual(
            pairedConnections: connections.connections,
            discoveredConnections: connections.discoveredConnections,
            slots: controllers.slots,
            isScanning: connections.isScanning,
            words: words
        )
    }

    var body: some View {
        let current = state
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView {
                    hero(current)
                        .frame(maxWidth: DishSize.welcomeColumn)
                        .padding(DishSpace.page)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
            }
            VStack(spacing: DishSpace.s6) {
                StepPips(pips: current.dots)
                bar(current)
            }
            .frame(maxWidth: DishSize.contentMaxReading)
            .padding(.horizontal, DishSpace.page)
            .padding(.vertical, DishSpace.s8)
            .frame(maxWidth: .infinity)
        }
        .background(DishTheme.background.ignoresSafeArea())
        .onExitCommand {
            if !connections.handleWelcomeExitCommand() {
                skip()
            }
        }
        .onChange(of: page) { _, next in
            if next == WelcomePage.findYourPc.rawValue {
                _ = connections.scanIfPermitted()
            }
        }
    }

    private func hero(_ current: WelcomeState) -> some View {
        VStack(spacing: DishSpace.s6) {
            if current.showsMark {
                BrandIcon(kind: .dish, state: .default, size: DishSize.welcomeMark)
            }
            SectionHeader(title: current.eyebrow)
            Text(current.title)
                .dishFont(.title)
                .foregroundColor(DishTheme.onSurface)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(current.body)
                .dishFont(.body)
                .foregroundColor(DishTheme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if current.showsFastTrack {
                FastTrackOnboardingView(
                    visual: fastTrackVisual,
                    onPlayPc: { pcId in
                        navigation.send(.welcome(.skip))
                        playSession.playApp(connectionId: pcId, appId: "desktop")
                    },
                    onPairPc: { pcId in
                        connections.pairConnection(pcId)
                    },
                    onOpenSetup: {
                        navigation.send(.welcome(.finish))
                    },
                    onOpenCustomConnection: {
                        connections.openCustomConnection()
                    },
                    onScanAgain: {
                        connections.scanAll()
                    }
                )
            }
            if let download = current.download {
                Button(download.title) { open(download.url) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private func bar(_ current: WelcomeState) -> some View {
        HStack(spacing: DishSpace.s4) {
            if let back = current.back {
                Button(back, action: goBack)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            Spacer()
            Button(current.skip, action: skip)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .keyboardShortcut(.cancelAction)
            Button(action: primary) {
                Text(current.primary)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func goBack() {
        if let previous = state.previousPage {
            page = previous
        }
    }

    /// Next turns the page; on the last page Finish enters Home cleanly (or Setup if pads attached).
    private func primary() {
        guard let next = state.nextPage else {
            navigation.send(.welcome(.skip))
            return
        }
        page = next
    }

    private func skip() {
        navigation.send(.welcome(.skip))
    }

    private func open(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}

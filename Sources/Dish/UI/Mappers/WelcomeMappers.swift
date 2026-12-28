// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Pure visual row for a discovered PC on Page 2 of first-run Welcome (D-102).
struct FastTrackDiscoveredPcRow: Equatable, Identifiable {
    let id: String
    let name: String
    let detail: String
    let actionTitle: String
}

/// Pure visual model for the wired D-102 Fast-Track Onboarding step.
struct FastTrackOnboardingVisual: Equatable {
    let step: FastTrackOnboardingStep
    let discoveredRows: [FastTrackDiscoveredPcRow]
    let isScanning: Bool
    let customConnectionTitle: String
    let scanAgainTitle: String
}

func fastTrackOnboardingVisual(
    pairedConnections: [ConnectionSummary],
    discoveredConnections: [ConnectionSummary],
    slots: [ControllerSlot],
    isScanning: Bool,
    words: L10n = .app
) -> FastTrackOnboardingVisual {
    let step = fastTrackOnboardingStep(
        pairedConnections: pairedConnections,
        discoveredConnections: discoveredConnections,
        slots: slots,
        words: words
    )
    let rows = discoveredConnections.prefix(4).map { pc in
        FastTrackDiscoveredPcRow(
            id: pc.id,
            name: connectionTitle(pc),
            detail: pc.address,
            actionTitle: words.pair
        )
    }
    return FastTrackOnboardingVisual(
        step: step,
        discoveredRows: Array(rows),
        isScanning: isScanning,
        customConnectionTitle: words.customConnection,
        scanAgainTitle: words.scanAgain
    )
}

/// Two-page multi-protocol first-run Welcome state (D-98, D-102):
/// Page 0 introduces streaming & controllers across Satellite / Sunshine / Apollo / Wolf / Punktfunk;
/// Page 1 mounts the live D-102 Fast-Track PC discovery & 1-click Play/Pair view.
struct WelcomeState: Equatable {
    let page: Int
    let eyebrow: String
    let title: String
    let body: String
    /// The dish mark heads the first page only.
    let showsMark: Bool
    /// True on Page 1 where `FastTrackOnboardingView` mounts live LAN discovery.
    let showsFastTrack: Bool
    /// Satellite download link offered on Page 0.
    let download: WelcomeLink?
    let dots: [StepPip]
    /// Nil on the first page.
    let back: String?
    let skip: String
    let primary: String
    /// The page Next turns to; nil on the last, where the primary is Finish.
    let nextPage: Int?
    /// The page Back turns to; nil on the first.
    let previousPage: Int?
}

struct WelcomeLink: Equatable {
    let title: String
    let url: URL?
}

/// The welcome's two pages, in order.
enum WelcomePage: Int, CaseIterable {
    case welcome
    case findYourPc
}

/// The welcome on `page`, clamped to the two pages.
func welcomeState(page: Int, words: L10n = .app) -> WelcomeState {
    let pages = WelcomePage.allCases
    let index = min(max(page, 0), pages.count - 1)
    let shown = pages[index]
    let last = index == pages.count - 1
    let text = welcomeWords(shown, words: words)
    return WelcomeState(
        page: index,
        eyebrow: text.eyebrow,
        title: text.title,
        body: text.body,
        showsMark: shown == .welcome,
        showsFastTrack: shown == .findYourPc,
        download: shown == .welcome ? WelcomeLink(title: words.openDownloadPage, url: URL(string: DishLinks.satellite)) : nil,
        dots: pages.indices.map { StepPip(id: $0, label: nil, phase: welcomeDot($0, current: index)) },
        back: index == 0 ? nil : words.back,
        skip: words.skip,
        primary: last ? words.finish : words.next,
        nextPage: last ? nil : index + 1,
        previousPage: index == 0 ? nil : index - 1
    )
}

private struct WelcomeWords {
    let eyebrow: String
    let title: String
    let body: String
}

private func welcomeWords(_ page: WelcomePage, words: L10n) -> WelcomeWords {
    switch page {
    case .welcome:
        WelcomeWords(
            eyebrow: words.welcomeEyebrow,
            title: words.playYourPcOnThisMac,
            body: words.welcomeMultiProtocolBody
        )
    case .findYourPc:
        WelcomeWords(
            eyebrow: words.connections,
            title: words.findYourPcTitle,
            body: words.findYourPcSubtitle
        )
    }
}

/// The dots light the page on screen; the ones before it are passed.
private func welcomeDot(_ index: Int, current: Int) -> StepPipPhase {
    if index == current {
        return .current
    }
    return index < current ? .done : .upcoming
}

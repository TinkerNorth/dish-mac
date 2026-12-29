// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-109 Unified Play Destination picker, Chromecast companion remote,
/// native Dish TV deduplication, and Cast target notifications.
extension L10n {

    // MARK: - Destination picker & Home pill

    func playOnDestination(_ destination: String) -> String {
        catalog.format("Play on: %@", destination)
    }

    var moveScreenToAction: String {
        catalog.text("Move screen")
    }

    var pullHereAction: String {
        catalog.text("Pull here")
    }

    var playDestinationTitle: String {
        catalog.text("Play destination")
    }

    var playDestinationThisMacGroup: String {
        thisMac
    }

    var playDestinationNativeSubtitle: String {
        nativeResolution
    }

    var playDestinationDishOnTvGroup: String {
        catalog.text("Dish on TV")
    }

    var playDestinationChromecastGroup: String {
        catalog.text("Chromecast and Cast TVs")
    }

    var playDestinationNativeBadge: String {
        catalog.text("Native Dish")
    }

    func playDestinationShowWebCast(_ tvName: String) -> String {
        catalog.format("Show web Cast for %@ (advanced)", tvName)
    }

    var playDestinationCastBlockedNote: String {
        catalog.text("Cast is paused while a private session is active on this PC.")
    }

    var playDestinationRefresh: String {
        catalog.text("Scan TVs")
    }

    var moonlightCastInfoNote: String {
        catalog.text("Casting to a TV requires Satellite on this PC.")
    }

    // MARK: - Cast companion remote

    var castRemoteAction: String {
        catalog.text("Remote")
    }

    func castCompanionTitle(_ targetName: String) -> String {
        audioStreamPlayingOnTarget(targetName)
    }

    var castTvSpeakers: String {
        catalog.text("TV speakers")
    }

    var castTvTelemetryLabel: String {
        catalog.text("TV telemetry")
    }

    var castOverlayIntro: String {
        catalog.text("Intro")
    }

    var castOverlayAlways: String {
        catalog.text("Always")
    }

    var castStopTvStream: String {
        catalog.text("Stop TV stream")
    }

    func castBoundControllers(_ count: Int) -> String {
        catalog.format("%lld controllers bound", count)
    }

    func castTargetNoLongerAvailable(_ targetName: String) -> String {
        catalog.format("%@ is no longer available on the network.", targetName)
    }
}

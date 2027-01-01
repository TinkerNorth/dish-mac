// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class PlayCardMappersTests: XCTestCase {

    private let grantedAccess = ScreenAccessFacts(
        hostScreenPresent: true,
        hostScreenSupported: true,
        hostScreenAvailable: true,
        hostSoundSupported: true,
        hostSoundAvailable: true,
        screenGranted: true
    )

    private func satellitePc(
        id: String = "mid:den",
        name: String = "Den",
        live: LinkState = .connected,
        isRetrying: Bool = false,
        identityChanged: Bool = false,
        pcBusy: Bool = false,
        lastCloseReason: CloseReason? = nil
    ) -> ConnectionSummary {
        ConnectionSummary(
            id: id,
            name: name,
            address: "10.0.0.5",
            live: live,
            boundSlotId: nil,
            kind: .satellite,
            lastCloseReason: lastCloseReason,
            pcBusy: pcBusy,
            identityChanged: identityChanged,
            isRetrying: isRetrying
        )
    }

    private func desktopApp(running: Bool = false) -> ScreenApp {
        ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: running, closing: false)
    }

    private func steamApp(running: Bool = false, closing: Bool = false) -> ScreenApp {
        ScreenApp(id: "steam-bp", kind: .steamBigPicture, name: "Steam Big Picture", running: running, closing: closing)
    }

    private func playniteApp(running: Bool = false) -> ScreenApp {
        ScreenApp(id: "playnite", kind: .playnite, name: "Playnite", running: running, closing: false)
    }

    func testPcWithoutScreenGrantHasNoPlayCard() {
        let cards = homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: ScreenAccessFacts())],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        )
        XCTAssertTrue(cards.isEmpty)
    }

    func testA1ToA3ReadyDesktopAndRunningApps() {
        let state = ScreenStateResponse(apps: [desktopApp(running: true), steamApp(running: true), playniteApp()])
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)
        let cards = homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": snap],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        )
        XCTAssertEqual(cards.count, 1)
        let card = cards[0]
        XCTAssertEqual(card.visual.statusText, "Ready")
        XCTAssertEqual(card.visual.accessibilitySummary, "Play, Den, Ready")
        XCTAssertNil(card.visual.soundButton)
        XCTAssertNil(card.visual.stopButton)
        XCTAssertEqual(card.visual.tiles.count, 3)
        // A19: Desktop never gets a running dot even if running=true.
        XCTAssertFalse(card.visual.tiles[0].isRunning)
        XCTAssertTrue(card.visual.tiles[1].isRunning)
        XCTAssertTrue(card.visual.tiles[1].accessibilityLabel.contains("Running"))
        XCTAssertFalse(card.visual.tiles[2].isRunning)
        XCTAssertTrue(card.visual.tiles.allSatisfy { !$0.isDisabled && !$0.isSelected })
        // Ready card offers only Open in context menu (never Show Here).
        XCTAssertEqual(playCardCommandGroups(card.commandSpec).flatMap(\.items).map(\.title), ["Open"])
    }

    func testA34ShowingHereInDesktopPlayWindow() throws {
        let offer = ScreenStreamOffer(id: 1, port: 9900, salt: "00", viewerTag: "abcd1234", aead: .chacha20poly1305)
        let state = ScreenStateResponse(
            apps: [desktopApp(), steamApp(running: true)],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .selfDevice,
            audio: ScreenAudioState(on: .selfDevice, route: .picture),
            stream: offer
        )
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)
        let cards = homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": snap],
            rememberedGrants: [:],
            playWindowOpenConnectionId: "mid:den",
            heldViewerTagHex: "abcd1234"
        )
        let card = try XCTUnwrap(cards.first)
        XCTAssertEqual(card.visual.statusText, "Showing here")
        XCTAssertNil(card.visual.soundButton, "Sound is already with the picture here")
        XCTAssertEqual(card.visual.stopButton?.isEnabled, true)
        XCTAssertTrue(card.visual.tiles[1].isSelected)
        XCTAssertEqual(
            playCardCommandGroups(card.commandSpec).flatMap(\.items).map(\.title),
            ["Open", "Stop"],
            "A34 with sound already here must not offer Sound Here or Show Here"
        )
    }

    func testA7A32OnNamedTvWithSoundOffHasStruckSpeakerAndTitleCaseMenu() throws {
        let state = ScreenStateResponse(
            apps: [desktopApp(), steamApp(running: true)],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice),
            audio: ScreenAudioState(on: .none, route: .off)
        )
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)
        let card = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": snap],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(card.visual.statusText, "On Living room TV")
        XCTAssertEqual(card.visual.soundButton?.symbolName, "speaker.slash")
        XCTAssertEqual(card.visual.soundButton?.tooltip, "Sound off")
        XCTAssertEqual(card.visual.soundButton?.isEnabled, true)
        let menuTitles = playCardCommandGroups(card.commandSpec).flatMap(\.items).map(\.title)
        XCTAssertEqual(menuTitles, ["Open", "Show Here", "Sound Here", "Sound with the Screen", "Stop"])
    }

    func testA29OnAnotherDeviceNoSoundSupportedDisablesSoundHere() throws {
        var noSound = grantedAccess
        noSound.hostSoundSupported = false
        let state = ScreenStateResponse(
            apps: [desktopApp(), steamApp(running: true)],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .other,
            audio: ScreenAudioState(on: .other, route: .picture)
        )
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: noSound, state: state)
        let card = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": snap],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(card.visual.statusText, "On another device")
        XCTAssertEqual(card.visual.soundButton?.isEnabled, false)
        XCTAssertEqual(card.visual.soundButton?.tooltip, "Sound not supported")
        XCTAssertNil(card.visual.stopButton, "Round-3: Home PlayCard hides Stop when video is on another device")
    }

    func testA15MoreThanThreeAppsUsesAllAppsCarryingHiddenRunningDotAndSelection() throws {
        let apps = [
            desktopApp(),
            steamApp(),
            playniteApp(),
            ScreenApp(id: "custom", kind: .unknown("retroarch"), name: "RetroArch", running: true, closing: false)
        ]
        let state = ScreenStateResponse(
            apps: apps,
            app: ScreenCurrentApp(id: "custom", state: .running),
            video: .other
        )
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)
        let card = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": snap],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(card.visual.tiles.count, 3)
        XCTAssertTrue(card.visual.tiles[2].isAllApps)
        XCTAssertEqual(card.visual.tiles[2].name, "All apps")
        XCTAssertTrue(card.visual.tiles[2].isRunning)
        XCTAssertTrue(card.visual.tiles[2].accessibilityLabel.contains("Running"))
        XCTAssertTrue(card.visual.tiles[2].isSelected)
    }

    func testA9A26A33NotConnectedAndConnectingKeepTilesLiveAndShowStartingOnPress() throws {
        let saved = RememberedScreenGrant(granted: true, apps: [desktopApp(), steamApp()])
        let notConnectedCard = try XCTUnwrap(homePlayCards(
            connections: [satellitePc(live: .ready)],
            snapshots: [:],
            rememberedGrants: ["mid:den": saved],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(notConnectedCard.visual.statusText, "Not connected")
        XCTAssertTrue(notConnectedCard.visual.tiles.allSatisfy { !$0.isDisabled })

        let pendingSnap = PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, pendingTileAppId: "steam-bp")
        let pendingCard = try XCTUnwrap(homePlayCards(
            connections: [satellitePc(live: .connecting)],
            snapshots: ["mid:den": pendingSnap],
            rememberedGrants: ["mid:den": saved],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(pendingCard.visual.statusText, "Starting…")
        XCTAssertEqual(pendingCard.visual.statusMark, .spinner)
        XCTAssertTrue(pendingCard.visual.tiles.allSatisfy { !$0.isDisabled && !$0.isSelected })
    }

    func testA22A25A28RefusalFalteringAndIdentityChangedDisableTiles() throws {
        var refused = grantedAccess
        refused.screenGranted = false
        refused.screenDenyReason = ProtocolConstants.hostDenyDisabledByHost
        let a22 = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: refused)],
            rememberedGrants: ["mid:den": RememberedScreenGrant(granted: true, apps: [desktopApp()])],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(a22.visual.statusText, "Screen off on the PC")
        XCTAssertTrue(a22.visual.tiles.allSatisfy(\.isDisabled))

        let tvState = ScreenStateResponse(
            apps: [desktopApp(), steamApp(running: true)],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .other)
        )
        let a25 = try XCTUnwrap(homePlayCards(
            connections: [satellitePc(live: .unstable)],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: tvState)],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(a25.visual.statusText, "Stopped responding")
        XCTAssertTrue(a25.visual.tiles.allSatisfy(\.isDisabled))
        XCTAssertEqual(a25.visual.soundButton?.isEnabled, false)
        XCTAssertEqual(a25.visual.stopButton?.isEnabled, false)

        let a28 = try XCTUnwrap(homePlayCards(
            connections: [satellitePc(live: .saved, identityChanged: true)],
            snapshots: [:],
            rememberedGrants: ["mid:den": RememberedScreenGrant(granted: true, apps: [desktopApp()])],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(a28.visual.statusText, "Security identity changed")
        XCTAssertEqual(a28.visual.pcFix?.title, "Pair again")
        XCTAssertTrue(a28.visual.tiles.allSatisfy(\.isDisabled))
    }

    /// The card stays for as long as the PC is remembered, with the fix of its PC card.
    func testAPcWhoseKeyIsGoneKeepsItsCardAndAMoonlightHostNeedsAPairingToHaveOne() throws {
        let cards = { (summary: ConnectionSummary) in
            homePlayCards(
                connections: [summary],
                snapshots: [:],
                rememberedGrants: [summary.id: RememberedScreenGrant(granted: true, apps: [self.desktopApp()])],
                playWindowOpenConnectionId: nil,
                heldViewerTagHex: nil
            )
        }
        var den = satellitePc(live: .found)
        den.record = .unpaired
        let card = try XCTUnwrap(cards(den).first)
        XCTAssertEqual(card.visual.statusText, "Found")
        XCTAssertEqual(card.visual.statusMark, .ring(DishTheme.muted))
        XCTAssertEqual(card.commandSpec.pcFix, .pair)
        XCTAssertTrue(card.visual.tiles.allSatisfy(\.isDisabled))
        den.record = .none
        XCTAssertEqual(cards(den), [])

        for (live, record) in [(LinkState.found, PairingRecord.unpaired), (.saved, .unpaired), (.stale, .refused)] {
            var host = ConnectionSummary(id: "moonlight:10.0.0.9", name: "Apollo", live: live, boundSlotId: nil, kind: .moonlight)
            host.record = record
            XCTAssertEqual(cards(host), [], "\(live)")
        }
    }

    func testA17SoundHereAloneHasActiveSoundButtonAndNoStopButton() throws {
        let offer = ScreenStreamOffer(id: 9, port: 9900, salt: "00", viewerTag: "abcd1234", aead: .chacha20poly1305)
        let state = ScreenStateResponse(
            apps: [desktopApp()],
            video: .none,
            audio: ScreenAudioState(on: .selfDevice, route: .device),
            stream: offer
        )
        let card = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: "abcd1234"
        ).first)
        XCTAssertEqual(card.visual.statusText, "Ready")
        XCTAssertEqual(card.visual.soundButton?.isActive, true)
        XCTAssertNil(card.visual.stopButton)
        XCTAssertTrue(card.soundHereIsOn)
    }

    func testA20ClosingAppSpeaksClosingInVoiceOver() throws {
        let state = ScreenStateResponse(
            apps: [desktopApp(), steamApp(running: true, closing: true)],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice)
        )
        let card = try XCTUnwrap(homePlayCards(
            connections: [satellitePc()],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state)],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertTrue(card.visual.tiles[1].accessibilityLabel.contains("Closing…"))
    }
}

final class PlayCardMappersRegressionTests: XCTestCase {

    private let grantedAccess = ScreenAccessFacts(
        hostScreenPresent: true,
        hostScreenSupported: true,
        hostScreenAvailable: true,
        hostSoundSupported: true,
        hostSoundAvailable: true,
        screenGranted: true
    )

    private let pc = ConnectionSummary(
        id: "mid:den",
        name: "Den",
        address: "10.0.0.5",
        live: .connected,
        boundSlotId: nil,
        kind: .satellite
    )

    func testDeviceRouteOmitsSoundWithScreen() throws {
        let desktop = ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: false, closing: false)
        let steam = ScreenApp(id: "steam-bp", kind: .steamBigPicture, name: "Steam Big Picture", running: true, closing: false)
        let offer = ScreenStreamOffer(id: 5, port: 9900, salt: "00", viewerTag: "abcd1234", aead: .chacha20poly1305)
        let selfSoundState = ScreenStateResponse(
            apps: [desktop, steam],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice),
            audio: ScreenAudioState(on: .selfDevice, route: .device),
            stream: offer
        )
        let selfCard = try XCTUnwrap(homePlayCards(
            connections: [pc],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: selfSoundState)],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: "abcd1234"
        ).first)
        XCTAssertEqual(
            playCardCommandGroups(selfCard.commandSpec).flatMap(\.items).map(\.title),
            ["Open", "Show Here", "Stop"],
            "Sound with the Screen must only appear when audio is off everywhere"
        )

        let otherSoundState = ScreenStateResponse(
            apps: [desktop, steam],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice),
            audio: ScreenAudioState(on: .other, route: .device)
        )
        let otherCard = try XCTUnwrap(homePlayCards(
            connections: [pc],
            snapshots: ["mid:den": PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: otherSoundState)],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        ).first)
        XCTAssertEqual(
            playCardCommandGroups(otherCard.commandSpec).flatMap(\.items).map(\.title),
            ["Open", "Show Here", "Sound Here", "Stop"]
        )
    }

    /// The card's own Wake PC is for every PC; a tile wakes only one that can then be played on.
    func testOnlyAPairedPcIsWokenByItsTiles() throws {
        for (record, disabled) in [(PairingRecord.paired, false), (.unpaired, true)] {
            let asleep = ConnectionSummary(
                id: "mid:den",
                name: "Den",
                live: .saved,
                boundSlotId: nil,
                macAddress: "AA:BB:CC:DD:EE:FF",
                record: record
            )
            let card = try XCTUnwrap(homePlayCards(
                connections: [asleep],
                snapshots: [:],
                rememberedGrants: [asleep.id: RememberedScreenGrant(granted: true)],
                playWindowOpenConnectionId: nil,
                heldViewerTagHex: nil
            ).first)
            XCTAssertEqual(card.visual.pcFix?.title, "Wake PC")
            XCTAssertEqual(card.visual.tiles.map(\.isDisabled), [disabled], "\(record)")
        }
    }

    func testRevokedCardStaysVisibleOnlyViaSessionIds() {
        let desktop = ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: false, closing: false)
        var revoked = grantedAccess
        revoked.screenGranted = false
        revoked.screenDenyReason = ProtocolConstants.hostDenyDisabledByHost
        let snap = PcScreenSnapshot(connectionId: "mid:den", access: revoked)
        let rememberedRevoked = RememberedScreenGrant(granted: false, apps: [desktop])
        let duringSession = homePlayCards(
            connections: [pc],
            snapshots: ["mid:den": snap],
            rememberedGrants: ["mid:den": rememberedRevoked],
            sessionVisiblePlayIds: ["mid:den"],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        )
        XCTAssertEqual(duringSession.first?.visual.statusText, "Screen off on the PC")

        let nextLaunch = homePlayCards(
            connections: [pc],
            snapshots: ["mid:den": snap],
            rememberedGrants: ["mid:den": rememberedRevoked],
            sessionVisiblePlayIds: [],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil
        )
        XCTAssertTrue(nextLaunch.isEmpty, "Revoked card must disappear on next Dish launch")
    }

    func testWakingPlayCardsExposeTonalCancelAndStillWaitingStatusAt15Seconds() throws {
        let sat = ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.2",
            live: .saved,
            boundSlotId: nil,
            macAddress: "AA:BB:CC:DD:EE:FF",
            record: .paired
        )
        let moon = ConnectionSummary(
            id: "moonlight:10.0.0.3",
            name: "Apollo",
            address: "10.0.0.3",
            live: .saved,
            boundSlotId: nil,
            kind: .moonlight,
            macAddress: "11:22:33:44:55:66",
            record: .paired
        )
        let grants = ["mid:den": RememberedScreenGrant(granted: true, apps: [ScreenApp(id: "desktop", kind: .desktop, name: "Desktop")])]

        let early = homePlayCards(
            connections: [sat, moon],
            snapshots: [:],
            rememberedGrants: grants,
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil,
            wakingConnectionIds: [sat.id, moon.id],
            wakeStillWaitingConnectionIds: []
        )
        XCTAssertEqual(early.count, 2)
        for card in early {
            XCTAssertEqual(card.visual.statusText, "Waking…")
            XCTAssertEqual(card.visual.statusMark, .spinner)
            XCTAssertEqual(card.visual.pcFix, PcTileVisual.ActionVisual(title: "Cancel", prominent: false))
            XCTAssertEqual(card.commandSpec.pcFix, .cancel)
        }

        let prolonged = homePlayCards(
            connections: [sat, moon],
            snapshots: [:],
            rememberedGrants: grants,
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil,
            wakingConnectionIds: [sat.id, moon.id],
            wakeStillWaitingConnectionIds: [sat.id, moon.id]
        )
        XCTAssertEqual(prolonged.count, 2)
        for card in prolonged {
            XCTAssertEqual(card.visual.statusText, "Still waiting for the PC")
            XCTAssertEqual(card.visual.statusMark, .spinner)
            XCTAssertEqual(card.visual.pcFix, PcTileVisual.ActionVisual(title: "Cancel", prominent: false))
            XCTAssertEqual(card.commandSpec.pcFix, .cancel)
        }
    }
}

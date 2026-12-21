// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-88 Final 4-Object Reorganization strings: pure-Bindings Home, calm readiness pills,
/// `HomeBindingCard`, hardware-focused `HomeControllerCard` + `ControllerPage`,
/// dedicated `EditBindingPage`, and enhanced `PcDetailPage`.
extension L10n {

    // MARK: - Home: Bindings & readiness pills

    var bindingsTitle: String {
        catalog.text("Bindings")
    }

    var addABinding: String {
        catalog.text("Add a binding")
    }

    var noActiveBindings: String {
        catalog.text("No active bindings")
    }

    var connectControllerToPcToStart: String {
        catalog.text("Connect a controller to a PC to start playing.")
    }

    var oneControllerReadyToBind: String {
        catalog.text("1 controller ready to bind")
    }

    func nControllersReadyToBind(_ count: Int) -> String {
        catalog.format("%lld controllers ready to bind", count)
    }

    func readySinglePc(_ name: String) -> String {
        catalog.format("Ready · %@", name)
    }

    func nPcsReady(_ count: Int) -> String {
        catalog.format("%lld PCs ready", count)
    }

    // MARK: - Binding card (B0–B29)

    var slotLabel: String {
        catalog.text("Slot")
    }

    var pausedLabel: String {
        catalog.text("Paused")
    }

    func pcFullNOfN(_ used: Int, _ total: Int) -> String {
        catalog.format("PC full · %lld of %lld", used, total)
    }

    var editBinding: String {
        catalog.text("Edit binding")
    }

    var openBinding: String {
        catalog.text("Open binding")
    }

    var bindElsewhere: String {
        catalog.text("Bind elsewhere")
    }

    var controllerSettings: String {
        catalog.text("Controller settings")
    }

    var switchToDirect: String {
        catalog.text("Switch to Direct")
    }

    var whatReachesYourGame: String {
        catalog.text("What reaches your game")
    }

    var cantBeRead: String {
        catalog.text("Can’t be read")
    }

    var couldntApply: String {
        catalog.text("Couldn’t apply")
    }

    var noFreeSlot: String {
        catalog.text("No free slot")
    }

    var needsDirect: String {
        catalog.text("Needs Direct")
    }

    var oneFeatureNeedsDirect: String {
        catalog.text("1 feature needs Direct")
    }

    func nFeaturesNeedDirect(_ count: Int) -> String {
        catalog.format("%lld features need Direct", count)
    }

    func needsDirectCount(_ count: Int) -> String {
        catalog.format("Needs Direct · %lld features need Direct", count)
    }

    var microphoneNeedsUsb: String {
        catalog.text("Microphone needs USB")
    }

    var microphoneOffOnPc: String {
        catalog.text("Microphone off on the PC")
    }

    var motionStopped: String {
        catalog.text("Motion stopped")
    }

    var speakerIsntPlaying: String {
        catalog.text("Speaker isn’t playing")
    }

    func nProblems(_ count: Int) -> String {
        catalog.format("%lld problems", count)
    }

    var waitingForController: String {
        catalog.text("Waiting for controller")
    }

    var waitingForPc: String {
        catalog.text("Waiting for PC")
    }

    var seeAll: String {
        catalog.text("See all")
    }

    var seeWhy: String {
        catalog.text("See why")
    }

    func ratesHzAndMs(_ hz: Int, _ ms: String) -> String {
        catalog.format("%lld Hz · %@", hz, ms)
    }

    func routeToDestination(_ destination: String) -> String {
        catalog.format("→ %@", destination)
    }

    // MARK: - Controllers & ControllerPage (C0–C15)

    var connectedLabel: String {
        catalog.text("Connected")
    }

    var directAvailable: String {
        catalog.text("Direct available")
    }

    var notConnected: String {
        catalog.text("Not connected")
    }

    var supportsLabel: String {
        catalog.text("Supports")
    }

    var sticksAndButtons: String {
        catalog.text("Sticks & buttons")
    }

    var steamBle: String {
        catalog.text("Steam BLE")
    }

    func streamingDestination(_ name: String) -> String {
        catalog.format("Streaming · %@", name)
    }

    func waitingDestination(_ name: String) -> String {
        catalog.format("Waiting · %@", name)
    }

    func checkingDestination(_ name: String) -> String {
        catalog.format("Checking… · %@", name)
    }

    var forgetController: String {
        catalog.text("Forget controller")
    }

    func forgetControllerBody(_ name: String) -> String {
        catalog.format("Saved preferences and dead zones for %@ will be cleared.", name)
    }

    var capabilitiesLabel: String {
        catalog.text("Capabilities")
    }

    // MARK: - PcDetailPage enhancements

    var bindAController: String {
        catalog.text("Bind a controller")
    }

    var editAddress: String {
        catalog.text("Edit address")
    }

    var saveAddress: String {
        catalog.text("Save address")
    }

    var liveTelemetry: String {
        catalog.text("Live telemetry")
    }

    var latencyLabel: String {
        catalog.text("Latency")
    }

    var activeControllersLabel: String {
        catalog.text("Active controllers")
    }

    var missedAcksLabel: String {
        catalog.text("Missed acks")
    }

    var reportsSentLabel: String {
        catalog.text("Reports sent")
    }

    func latencyWithP99(_ p50: String, _ p99: String) -> String {
        catalog.format("%@ · p99 %@", p50, p99)
    }
}

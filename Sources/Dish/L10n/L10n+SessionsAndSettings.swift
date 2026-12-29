// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Dish 1.0 strings: cards (C0–C32, P0–P29), live session popover (S0–S9),
/// detail pages (ControllerPage, BindingEditorPage, PcDetailPage), confirmations (D-71),
/// MenuBarExtra (D-79), and canonical 9-section Settings (D-25, D-69, D-72).
extension L10n {

    // MARK: - Cards (C0–C32, P0–P29)

    var addAController: String {
        catalog.text("Add a controller")
    }

    var noControllersYet: String {
        catalog.text("No controllers yet")
    }

    var wiredOrBluetooth: String {
        catalog.text("Wired or Bluetooth.")
    }

    var noPcsYet: String {
        catalog.text("No PCs yet")
    }

    var installSatelliteOrAddMoonlight: String {
        catalog.text("Install Satellite on a PC, or add a Moonlight host.")
    }

    var pcsTitle: String {
        catalog.text("PCs")
    }

    var notSet: String {
        catalog.text("Not set")
    }

    var notStreaming: String {
        catalog.text("Not streaming")
    }

    var applyingEllipsis: String {
        catalog.text("Applying…")
    }

    var waiting: String {
        catalog.text("Waiting")
    }

    var couldntBind: String {
        catalog.text("Couldn’t bind")
    }

    var tryAgain: String {
        catalog.text("Try again")
    }

    var tryAgainInAMoment: String {
        catalog.text("Try again in a moment")
    }

    var microphoneNeedsAccess: String {
        catalog.text("Microphone needs access")
    }

    var mouseControlIsOff: String {
        catalog.text("Mouse control is off")
    }

    var mouseControlNotSupported: String {
        catalog.text("Mouse control not supported")
    }

    var playerLedsNeedDirect: String {
        catalog.text("Player LEDs need Direct")
    }

    var pcIsBusy: String {
        catalog.text("PC is busy")
    }

    var securityIdentityChanged: String {
        catalog.text("Security identity changed")
    }

    var itsKeyNoLongerMatches: String {
        catalog.text("Its key no longer matches")
    }

    var sessionEndedTitle: String {
        catalog.text("Session ended")
    }

    var replacedByANewerSession: String {
        catalog.text("Replaced by a newer session")
    }

    var disconnectedOnThePc: String {
        catalog.text("Disconnected on the PC")
    }

    var thePcForgotThisDevice: String {
        catalog.text("The PC forgot this device")
    }

    var asleepOrOffTheNetwork: String {
        catalog.text("Asleep or off the network")
    }

    var confirmCodeOnThePc: String {
        catalog.text("Confirm code on the PC")
    }

    var pairedNotConnected: String {
        catalog.text("Paired, not connected")
    }

    var stoppedResponding: String {
        catalog.text("Stopped responding")
    }

    var updateNeeded: String {
        catalog.text("Update needed")
    }

    var howToUpdate: String {
        catalog.text("How to update")
    }

    var updateDish: String {
        updateDishMenu
    }

    var pairAgain: String {
        catalog.text("Pair again")
    }

    var reconnectNow: String {
        catalog.text("Reconnect now")
    }

    var reachingThePc: String {
        catalog.text("Reaching the PC")
    }

    var sendsToLabel: String {
        catalog.text("Sends to")
    }

    var ratesLabel: String {
        catalog.text("Rates")
    }

    var slotsLabel: String {
        catalog.text("Slots")
    }

    var pointerLabel: String {
        catalog.text("Pointer")
    }

    var moonlightHost: String {
        catalog.text("Moonlight host")
    }

    var usbDirect: String {
        catalog.text("USB · Direct")
    }

    var usbStandard: String {
        catalog.text("USB · Standard")
    }

    var connectingEllipsis: String {
        connecting
    }

    var pairingEllipsis: String {
        pairing
    }

    func latencyMs(_ ms: Int) -> String {
        catalog.format("%lld ms", ms)
    }

    func nPads(_ count: Int) -> String {
        catalog.format("%lld pads", count)
    }

    func slotNOfN(_ index: Int, _ total: Int) -> String {
        catalog.format("Slot %lld of %lld", index, total)
    }

    func nOfN(_ used: Int, _ total: Int) -> String {
        catalog.format("%lld of %lld", used, total)
    }

    func nOfNNYours(_ used: Int, _ total: Int, _ yours: Int) -> String {
        catalog.format("%lld of %lld · %lld yours", used, total, yours)
    }

    func nOfNNElsewhere(_ used: Int, _ total: Int, _ elsewhere: Int) -> String {
        catalog.format("%lld of %lld · %lld elsewhere", used, total, elsewhere)
    }

    func nOfNNYoursNElsewhere(_ used: Int, _ total: Int, _ yours: Int, _ elsewhere: Int) -> String {
        catalog.format("%lld of %lld · %lld yours · %lld elsewhere", used, total, yours, elsewhere)
    }

    func needsSatelliteVOrLater(_ version: String) -> String {
        catalog.format("Needs Satellite %@ or later", version)
    }

    func needsDishVOrLater(_ version: String) -> String {
        catalog.format("Needs Dish %@ or later", version)
    }

    func retryingInNSlotsHeld(_ seconds: Int) -> String {
        catalog.format("Retrying in %lld s · slots held", seconds)
    }

    // MARK: - Live sessions (D-69 S0–S9) & MenuBarExtra (D-79)

    func nPcsStreamingNPads(_ pcs: Int, _ pads: Int) -> String {
        catalog.format("%lld PCs · Streaming · %lld pads", pcs, pads)
    }

    func nPcsStoppedResponding(_ pcs: Int) -> String {
        catalog.format("%lld PCs · Stopped responding", pcs)
    }

    func nPcsConnectionIssues(_ pcs: Int) -> String {
        catalog.format("%lld PCs · Connection issues", pcs)
    }

    func reconnectNPcs(_ count: Int) -> String {
        catalog.format("Reconnect %lld PCs", count)
    }

    var stopStreaming: String {
        catalog.text("Stop streaming")
    }

    // MARK: - Confirmations & Toasts (D-71)

    var quitWhileStreamingTitle: String {
        catalog.text("Quit while streaming?")
    }

    func quitWhileStreamingSingle(_ pcName: String) -> String {
        catalog.format("%@ is currently streaming. Quitting will drop your controller connection.", pcName)
    }

    func quitWhileStreamingMany(_ count: Int) -> String {
        catalog.format("%lld PCs are currently streaming. Quitting will drop your controller connections.", count)
    }

    func unbindTitle(_ controllerName: String) -> String {
        catalog.format("Unbind %@?", controllerName)
    }

    func unbindLiveBody(_ controllerName: String, _ pcName: String) -> String {
        catalog.format("Unbinding now will drop %@ from %@ immediately.", controllerName, pcName)
    }

    func unboundToast(_ controllerName: String) -> String {
        catalog.format("Unbound %@", controllerName)
    }

    var undo: String {
        catalog.text("Undo")
    }

    func forgetTitle(_ name: String) -> String {
        forgetQuestion(name)
    }

    var forgetWarningBody: String {
        pairingKeyIsDeleted
    }

    func forgetPcWithBindingsBody(_ pcName: String, _ controllers: String) -> String {
        catalog.format("Forgetting %@ will unpair it and drop bindings for: %@.", pcName, controllers)
    }

    var discardUnsavedChanges: String {
        leaveWithoutApplying
    }

    var bindingHasUnappliedChanges: String {
        changesWillBeDiscarded
    }

    var controllerDisconnected: String {
        catalog.text("Controller disconnected")
    }

    var plugItBackInToConfigure: String {
        catalog.text("Plug the controller back in to configure its binding.")
    }

    // MARK: - Detail pages & 12-feature F1–F3 matrix (D-70)

    var pcDetails: String {
        catalog.text("PC details")
    }

    var controllerDetails: String {
        catalog.text("Controller details")
    }

    var extendedButtons: String {
        catalog.text("Extended buttons")
    }

    var micMuteLed: String {
        catalog.text("Mic mute LED")
    }

    func lastUsedOn(_ pcName: String) -> String {
        catalog.format("Last used on %@", pcName)
    }

    var slotsUsed: String {
        catalog.text("Slots used")
    }

    func nOfNSlotsUsed(_ used: Int, _ total: Int) -> String {
        catalog.format("%lld of %lld slots used", used, total)
    }

    var securityFingerprint: String {
        catalog.text("Security fingerprint")
    }

    var notPinnedYet: String {
        catalog.text("Not pinned yet")
    }

    var mouseControlLabel: String {
        catalog.text("Mouse control")
    }

    var allowed: String {
        catalog.text("Allowed")
    }

    var disabledOnPc: String {
        catalog.text("Disabled on PC")
    }

    var notSupported: String {
        catalog.text("Not supported")
    }

    var unavailableLabel: String {
        catalog.text("Unavailable")
    }

    func protocolVersionLabel(_ version: Int) -> String {
        catalog.format("Protocol %lld", version)
    }

    var boundControllers: String {
        catalog.text("Bound controllers")
    }

    var noControllersBoundToThisPc: String {
        catalog.text("No controllers bound to this PC.")
    }

    var appToLaunch: String {
        catalog.text("App to launch")
    }

    // MARK: - 9-section Settings (D-25, D-69, D-72)

    var thisDeviceSection: String {
        catalog.text("This device")
    }

    var deviceNameLabel: String {
        catalog.text("Device name")
    }

    var deviceNameDetail: String {
        catalog.text("Shown to PCs during pairing and live sessions.")
    }

    var textSizeLabel: String {
        catalog.text("Text size")
    }

    var textSizeDefault: String {
        catalog.text("Default")
    }

    var textSizeLarge: String {
        catalog.text("Large")
    }

    var powerAndScreenSection: String {
        catalog.text("Power and screen")
    }

    var macClamshellHonestyCallout: String {
        paragraph(
            catalog.text("Dish keeps this Mac awake while streaming with the lid open."),
            catalog.text("Closing the lid follows macOS clamshell rules (power and an external display).")
        )
    }

    var platformAndInputSection: String {
        catalog.text("Platform and input")
    }

    var platformAndInputNote: String {
        catalog.text("USB controllers use Standard input by default; opt-in Direct mode unlocks extra features per controller.")
    }

    var updatesAndControllerDbSection: String {
        catalog.text("Updates and controller database")
    }

    var keyboardShortcutsTitle: String {
        catalog.text("Keyboard shortcuts")
    }

    var shortcutSwitchSections: String {
        catalog.text("Switch sections")
    }

    var shortcutOpenSettings: String {
        catalog.text("Open Settings")
    }

    var shortcutOpenCard: String {
        catalog.text("Open focused card")
    }

    var shortcutCancelPairing: String {
        catalog.text("Cancel pairing or connecting")
    }

    var shortcutTextSize: String {
        catalog.text("Make text bigger or smaller")
    }

    var shortcutGoBack: String {
        catalog.text("Go back")
    }

    var diagnosticsAndSupportSection: String {
        catalog.text("Diagnostics and support")
    }

    var crashReportingOptInDisclosure: String {
        paragraph(
            catalog.text("Crash reports are off by default."),
            catalog.text("When enabled, only anonymous crash traces are sent, never controller inputs, addresses, or pairing keys.")
        )
    }

    var aboutAndSupportDishSection: String {
        catalog.text("About and Support Dish")
    }

    // MARK: - Unified Controller & Binding Flow (D-82)

    var thisController: String {
        catalog.text("This controller")
    }

    var offInSettings: String {
        catalog.text("Off in Settings")
    }

    var goToSettings: String {
        catalog.text("Go to Settings")
    }

    var moonlightKind: String {
        catalog.text("Moonlight")
    }
}

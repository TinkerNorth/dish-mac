// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 6 screen, sound, apps, Home Play cards (D-91), and dedicated
/// macOS Play window & menus (D-94, D-61 Title Case for menus).
extension L10n {

    // MARK: - Sections & labels

    var play: String {
        catalog.text("Play")
    }

    var screenAndSound: String {
        catalog.text("Screen and sound")
    }

    var screenLabel: String {
        catalog.text("Screen")
    }

    var appsLabel: String {
        catalog.text("Apps")
    }

    var showOn: String {
        catalog.text("Show on")
    }

    var soundLabel: String {
        catalog.text("Sound")
    }

    var pictureLabel: String {
        catalog.text("Picture")
    }

    // MARK: - Host pipeline (D-95)

    var hostPipelineLabel: String {
        catalog.text("Host pipeline")
    }

    var virtualDisplay: String {
        catalog.text("Virtual display")
    }

    var physicalMonitor: String {
        catalog.text("Physical monitor")
    }

    var hdr10Label: String {
        catalog.text("HDR10")
    }

    var sdrLabel: String {
        catalog.text("SDR")
    }

    var virtualSound: String {
        catalog.text("Virtual sound")
    }

    var sharedSpeakers: String {
        catalog.text("Shared speakers")
    }

    var softwareEncoding: String {
        catalog.text("Software encoding")
    }

    var usingSoftwareEncodingOnThePc: String {
        catalog.text("Using software encoding on the PC.")
    }

    var allApps: String {
        catalog.text("All apps")
    }

    var desktopApp: String {
        catalog.text("Desktop")
    }

    // MARK: - Play card & screen status words

    var showingHere: String {
        catalog.text("Showing here")
    }

    func onTarget(_ name: String) -> String {
        catalog.format("On %@", name)
    }

    var onAnotherDevice: String {
        catalog.text("On another device")
    }

    var startingEllipsis: String {
        catalog.text("Starting…")
    }

    var closingEllipsis: String {
        catalog.text("Closing…")
    }

    func appIsStillRunning(_ appName: String) -> String {
        catalog.format("%@ is still running.", appName)
    }

    var running: String {
        catalog.text("Running")
    }

    var stopped: String {
        catalog.text("Stopped")
    }

    func stoppedOnPc(_ pcName: String) -> String {
        catalog.format("Stopped on %@.", pcName)
    }

    var appClosed: String {
        catalog.text("App closed")
    }

    var couldntStart: String {
        catalog.text("Couldn't start")
    }

    var couldntShowTheScreen: String {
        catalog.text("Couldn't show the screen")
    }

    var couldntPlayTheSound: String {
        catalog.text("Couldn't play the sound")
    }

    var screenOffOnThePc: String {
        catalog.text("Screen off on the PC")
    }

    var screenNotSupported: String {
        catalog.text("Screen not supported")
    }

    var screenNotAvailable: String {
        catalog.text("Screen not available")
    }

    var soundOff: String {
        catalog.text("Sound off")
    }

    var soundNotSupported: String {
        catalog.text("Sound not supported")
    }

    var soundStopped: String {
        catalog.text("Sound stopped")
    }

    var anotherDeviceTookTheSound: String {
        catalog.text("Another device took the sound")
    }

    var soundConnectionLost: String {
        catalog.text("Sound connection lost")
    }

    // MARK: - PC detail Screen and sound rows & hints

    var turnOnAllowScreenAndSoundHint: String {
        catalog.text("Turn on “Allow screen and sound” in Satellite on the PC.")
    }

    var openSettingsInSatelliteHint: String {
        catalog.text("Open Settings in Satellite on the PC to see why.")
    }

    var lookingForTvs: String {
        catalog.text("Looking for TVs…")
    }

    var noTvsFound: String {
        catalog.text("No TVs found")
    }

    var thisMac: String {
        catalog.text("This Mac")
    }

    var withTheScreen: String {
        catalog.text("With the screen")
    }

    // MARK: - Inline controls & tooltips (sentence case)

    var soundHere: String {
        catalog.text("Sound here")
    }

    var showHere: String {
        catalog.text("Show here")
    }

    var soundWithTheScreen: String {
        catalog.text("Sound with the screen")
    }

    var closeApp: String {
        catalog.text("Close app")
    }

    var resume: String {
        catalog.text("Resume")
    }

    var leaveStream: String {
        catalog.text("Leave stream")
    }

    var leaveStreamDescription: String {
        catalog.text("Stops viewing here. The app keeps running on the PC so you can resume later.")
    }

    var forceClose: String {
        catalog.text("Force close")
    }

    var telemetry: String {
        catalog.text("Telemetry")
    }

    var muteAction: String {
        catalog.text("Mute")
    }

    var unmuteAction: String {
        catalog.text("Unmute")
    }

    var fullScreenAction: String {
        catalog.text("Full screen")
    }

    var exitFullScreenAction: String {
        catalog.text("Exit full screen")
    }

    var captureVirtual: String {
        catalog.text("Virtual")
    }

    var captureMirror: String {
        catalog.text("Mirror")
    }

    var soundOn: String {
        catalog.text("Sound on")
    }

    var soundElsewhere: String {
        catalog.text("Sound elsewhere")
    }

    var noSound: String {
        catalog.text("No sound")
    }

    // MARK: - Dialogs, notes, toasts & Now Playing

    func closeAppTitle(_ appName: String) -> String {
        catalog.format("Close %@?", appName)
    }

    func forceCloseAppTitle(_ appName: String) -> String {
        catalog.format("Force close %@?", appName)
    }

    func forceCloseAppMessage(_ appName: String) -> String {
        catalog.format("Unsaved progress in %@ will be lost.", appName)
    }

    var closeAppMessage: String {
        catalog.text("The PC asks the app to close. Anything not saved in the app may be lost.")
    }

    var closeCurrentAppStopsPicture: String {
        catalog.text("The picture stops on every device when it has closed.")
    }

    func closeAppForAllViewersMessage(_ appName: String, _ count: Int) -> String {
        catalog.format("Closes %@ for all %lld viewers. Unsaved progress may be lost.", appName, count)
    }

    func theScreenStaysOn(_ tvName: String) -> String {
        catalog.format("The screen stays on %@.", tvName)
    }

    func alsoStopsTheScreenOn(_ tvName: String) -> String {
        catalog.format("Also stops the screen on %@.", tvName)
    }

    func controllerBoundToPc(_ controllerName: String, _ pcName: String) -> String {
        catalog.format("%@ bound to %@", controllerName, pcName)
    }

    func controllersBoundToPc(_ count: Int, _ pcName: String) -> String {
        catalog.format("%lld controllers bound to %@", count, pcName)
    }

    var pcSound: String {
        catalog.text("PC sound")
    }

    func soundOnPc(_ pcName: String) -> String {
        catalog.format("Sound on %@", pcName)
    }

    // MARK: - Picture figures

    func pictureFiguresWithLatency(_ width: Int, _ height: Int, _ fps: Int, _ latencyMs: Int) -> String {
        catalog.format("%@ × %@ · %lld fps · %lld ms", String(width), String(height), fps, latencyMs)
    }

    func pictureFigures(_ width: Int, _ height: Int, _ fps: Int) -> String {
        catalog.format("%@ × %@ · %lld fps", String(width), String(height), fps)
    }

    func telemetryRttMs(_ ms: String) -> String {
        catalog.format("RTT %@ ms", ms)
    }

    func telemetryDecodeMs(_ ms: String) -> String {
        catalog.format("dec %@ ms", ms)
    }

    func telemetryMbps(_ mbps: String) -> String {
        catalog.format("%@ Mbps", mbps)
    }

    func telemetryLossPercent(_ percent: String) -> String {
        catalog.format("%@%% loss", percent)
    }

    // MARK: - macOS Menu items (Title Case, D-61)

    var showHereMenu: String {
        catalog.text("Show Here")
    }

    var soundHereMenu: String {
        catalog.text("Sound Here")
    }

    var soundWithTheScreenMenu: String {
        catalog.text("Sound with the Screen")
    }

    var showTelemetryMenu: String {
        catalog.text("Show Telemetry")
    }

    var hideTelemetryMenu: String {
        catalog.text("Hide Telemetry")
    }

    var fullScreenMenu: String {
        catalog.text("Full Screen")
    }

    var exitFullScreenMenu: String {
        catalog.text("Exit Full Screen")
    }

    var leaveStreamMenu: String {
        catalog.text("Leave Stream")
    }

    var closeAppMenu: String {
        catalog.text("Close App")
    }

    var forceCloseMenu: String {
        catalog.text("Force Close")
    }

    var stopPlayingTheSoundMenu: String {
        catalog.text("Stop Playing the Sound")
    }

    var playMenu: String {
        play
    }

    // MARK: - Accessibility

    func playAppOnPc(_ appName: String, _ pcName: String) -> String {
        catalog.format("Play %@ on %@", appName, pcName)
    }

    func playAppOnPcShownOn(_ appName: String, _ pcName: String, _ place: String) -> String {
        catalog.format("Play %@ on %@, shown on %@", appName, pcName, place)
    }

    func playAppOnPcShownOnAnotherDevice(_ appName: String, _ pcName: String) -> String {
        catalog.format("Play %@ on %@, shown on another device", appName, pcName)
    }
}

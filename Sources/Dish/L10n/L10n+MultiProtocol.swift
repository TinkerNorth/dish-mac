// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-98, D-99, D-101, and D-102 strings: universal multi-protocol connection,
/// vendor-accurate pairing, Game Mode vs. Desktop Mode, Wake-on-LAN, Stream
/// Quick Settings, 3-mode Telemetry HUD, single-fix diagnostics, and fast-track onboarding.
extension L10n {

    // MARK: - D-98 Universal multi-protocol & vendor pairing

    var sunshineApolloLabel: String {
        catalog.text("Sunshine / Apollo")
    }

    var punktfunkLabel: String {
        catalog.text("Punktfunk")
    }

    var customAddressAutoHint: String {
        catalog.text("Dish detects Satellite, Sunshine, Apollo, Wolf or Punktfunk automatically.")
    }

    func customAddressNoAnswerAuto(_ address: String) -> String {
        catalog.format("No PC answered at %@. Check that it is running on the same network.", address)
    }

    func enterPinInVendor(_ pin: String, _ vendor: String, _ pcName: String) -> String {
        catalog.format("Enter %@ in %@ on %@.", pin, vendor, pcName)
    }

    var openWebUi: String {
        catalog.text("Open web UI")
    }

    var moonlightViewOnlyHint: String {
        catalog.text("This PC granted view-only access. Enable input in Apollo settings to control apps.")
    }

    var protocolOverrideLabel: String {
        catalog.text("Streaming protocol")
    }

    // MARK: - D-99 Game Mode vs. Desktop Mode & App Library

    var gameMode: String {
        catalog.text("Game")
    }

    var desktopMode: String {
        catalog.text("Desktop")
    }

    func inputModeLabel(_ mode: String) -> String {
        catalog.format("Input: %@", mode)
    }

    var captureInputAction: String {
        catalog.text("Capture keyboard and mouse")
    }

    var releasePointerAction: String {
        catalog.text("Release pointer")
    }

    var pointerCapturedHint: String {
        catalog.text("Pointer locked. Press Option+Command+O or hold Esc to release.")
    }

    var specialKeys: String {
        catalog.text("Special keys")
    }

    var winCmdKey: String {
        catalog.text("Win / Cmd")
    }

    var altTabKey: String {
        catalog.text("Alt+Tab")
    }

    var ctrlAltDelKey: String {
        catalog.text("Ctrl+Alt+Del")
    }

    var escKey: String {
        catalog.text("Esc")
    }

    var clipboardLabel: String {
        catalog.text("Clipboard")
    }

    var sendClipboard: String {
        catalog.text("Send clipboard")
    }

    var clipboardSyncLabel: String {
        catalog.text("Sync clipboard for this PC")
    }

    var swapCmdCtrlLabel: String {
        catalog.text("Swap Command and Control")
    }

    var switchApp: String {
        catalog.text("Switch app")
    }

    var searchAppsPlaceholder: String {
        catalog.text("Search apps")
    }

    var recentAppsSection: String {
        catalog.text("Recent")
    }

    var launchersSection: String {
        catalog.text("Launchers")
    }

    var gamesSection: String {
        catalog.text("Games")
    }

    var noAppsMatchSearch: String {
        catalog.text("No matching apps")
    }

    var showControlsMenu: String {
        catalog.text("Show Controls")
    }

    var toggleInputModeMenu: String {
        catalog.text("Switch Game / Desktop Mode")
    }

    // MARK: - D-101 Wake-on-LAN, Stream Quick Settings & 3-Mode Telemetry HUD

    var wakePc: String {
        catalog.text("Wake PC")
    }

    var wakePcMenu: String {
        catalog.text("Wake PC")
    }

    var wakingEllipsis: String {
        catalog.text("Waking…")
    }

    var stillWaitingForThePc: String {
        catalog.text("Still waiting for the PC")
    }

    var didNotWake: String {
        catalog.text("Did not wake")
    }

    var macAddressLabel: String {
        catalog.text("MAC address")
    }

    var macAddressPlaceholder: String {
        catalog.text("AA:BB:CC:DD:EE:FF")
    }

    var putPcToSleep: String {
        catalog.text("Put PC to sleep")
    }

    func putPcToSleepTitle(_ pcName: String) -> String {
        catalog.format("Put %@ to sleep?", pcName)
    }

    func putPcToSleepMessage(_ pcName: String) -> String {
        catalog.format("Any active stream on %@ will disconnect.", pcName)
    }

    var quickSettings: String {
        videoStreamAction
    }

    var streamQualitySection: String {
        catalog.text("Stream quality")
    }

    var resolutionLabel: String {
        catalog.text("Resolution")
    }

    var refreshRateLabel: String {
        catalog.text("Refresh rate")
    }

    var bitrateLabel: String {
        catalog.text("Max bitrate")
    }

    var hdrLabel: String {
        catalog.text("HDR")
    }

    var framePacingLabel: String {
        catalog.text("Frame pacing")
    }

    var pacingLowestLatency: String {
        catalog.text("Lowest latency")
    }

    var pacingBalanced: String {
        catalog.text("Balanced")
    }

    var pacingSmooth: String {
        catalog.text("Smooth")
    }

    var codecLabel: String {
        catalog.text("Codec")
    }

    var audioFormatLabel: String {
        catalog.text("Sound format")
    }

    var audioStereo: String {
        catalog.text("Stereo (2.0)")
    }

    var audioSurround51: String {
        catalog.text("5.1 surround")
    }

    var audioSurround71: String {
        catalog.text("7.1 surround")
    }

    var resetToAuto: String {
        catalog.text("Reset to Auto")
    }

    var telemetryCompact: String {
        catalog.text("Compact")
    }

    var telemetryFull: String {
        catalog.text("Full")
    }

    func telemetryModeLabel(_ mode: String) -> String {
        catalog.format("Telemetry: %@", mode)
    }

    func telemetryCaptureMs(_ ms: String) -> String {
        catalog.format("cap %@ ms", ms)
    }

    func telemetryEncodeMs(_ ms: String) -> String {
        catalog.format("enc %@ ms", ms)
    }

    func telemetryRenderMs(_ ms: String) -> String {
        catalog.format("ren %@ ms", ms)
    }

    func telemetryFecRecovered(_ count: Int) -> String {
        catalog.format("FEC %lld", count)
    }

    func telemetryDroppedFrames(_ count: Int) -> String {
        catalog.format("drop %lld", count)
    }

    var cycleTelemetryMenu: String {
        catalog.text("Cycle Telemetry HUD")
    }

    // MARK: - D-102 Actionable diagnostics & fast-track onboarding

    func udpMediaPortBlocked(_ pcName: String, _ port: Int) -> String {
        catalog.format(
            "Connected to %@, but video packets didn’t arrive. Check that UDP port %@ is open in your PC firewall.",
            pcName,
            String(port)
        )
    }

    func headlessMonitorOff(_ pcName: String) -> String {
        catalog.format("%@’s monitor is off. Turn on Virtual display in Satellite to play headless.", pcName)
    }

    var congestionDetectedHint: String {
        catalog.text("Network congestion detected. Lower bitrate to 15 Mbps.")
    }

    var lowerBitrateAction: String {
        catalog.text("Lower bitrate")
    }

    func decoderFallbackFailed(_ codec: String, _ pcName: String) -> String {
        catalog.format("This device couldn’t decode %@ from %@.", codec, pcName)
    }

    var switchToH264Action: String {
        catalog.text("Switch to H.264")
    }

    var checkConnectionAction: String {
        catalog.text("Check connection")
    }

    var howToFixAction: String {
        catalog.text("How to fix")
    }

    var welcomePlaySubtitle: String {
        catalog.text("Play your PC on this screen, or bring your controllers over your local network.")
    }

    var findYourPcTitle: String {
        catalog.text("Find your PC")
    }

    var findYourPcSubtitle: String {
        catalog.text("Dish is scanning your local network for ready PCs.")
    }

    var readyToGoTitle: String {
        catalog.text("Ready to go")
    }

    func playPcNow(_ pcName: String) -> String {
        catalog.format("Play %@ now", pcName)
    }

    var startPlaying: String {
        catalog.text("Start playing")
    }
}

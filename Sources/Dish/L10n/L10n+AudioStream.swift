// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Satellite Play Command Overlay "Audio stream" popover and Bitrate guide strings.
extension L10n {

    // MARK: - Audio stream action & live state

    var videoStreamAction: String {
        catalog.text("Video stream")
    }

    var videoStreamMenu: String {
        catalog.text("Video Stream")
    }

    var audioStreamMenu: String {
        catalog.text("Audio Stream")
    }

    var audioStreamAction: String {
        catalog.text("Audio stream")
    }

    var audioStreamLiveState: String {
        catalog.text("Live audio state")
    }

    var audioStreamStatusLabel: String {
        catalog.text("Status")
    }

    var audioStreamFormatLabel: String {
        catalog.text("Format")
    }

    var audioStreamCaptureLabel: String {
        catalog.text("PC capture")
    }

    var audioStreamBufferLabel: String {
        catalog.text("Output buffer")
    }

    var audioStreamUnderrunsLabel: String {
        catalog.text("Underruns")
    }

    var audioStreamPlaying: String {
        catalog.text("Playing on this Mac")
    }

    var audioStreamWaiting: String {
        catalog.text("Waiting for audio")
    }

    var audioStreamMutedLocally: String {
        catalog.text("Muted on this Mac")
    }

    var audioStreamOff: String {
        catalog.text("Stream sound off")
    }

    var audioStreamOtherDevice: String {
        catalog.text("Playing on another device")
    }

    func audioStreamPlayingOnTarget(_ name: String) -> String {
        catalog.format("Playing on %@", name)
    }

    var audioStreamOutputDeviceLabel: String {
        catalog.text("Output device")
    }

    var audioStreamHardwareBufferLabel: String {
        catalog.text("Hardware buffer")
    }

    func audioStreamHardwareBufferMs(_ ms: Int, _ frames: Int) -> String {
        catalog.format("%lld ms (%lld frames)", ms, frames)
    }

    var audioStreamRouteThisMacOnly: String {
        catalog.text("This Mac only")
    }

    var audioStreamRouteHereAndPc: String {
        catalog.text("Here + PC speakers")
    }

    var audioStreamRoutePcSpeakersOnly: String {
        catalog.text("PC speakers only")
    }

    func audioStreamAutoResolvedFormat(_ format: String) -> String {
        catalog.format("Auto (%@)", format)
    }

    func audioStreamCapturedMismatch(_ captured: String, _ requested: String) -> String {
        catalog.format("PC is capturing %@ from its current speakers. Switch to Virtual sound for %@.", captured, requested)
    }

    var audioStreamCaptureInactive: String {
        catalog.text("Inactive")
    }

    func audioStreamBufferMs(_ queuedMs: Int, _ targetMs: Int) -> String {
        catalog.format("%lld ms (target %lld ms)", queuedMs, targetMs)
    }

    // MARK: - Audio stream controls

    var audioStreamRouteLabel: String {
        catalog.text("Stream sound")
    }

    var audioStreamRouteHelp: String {
        catalog.text("Controls whether the PC streams audio alongside the screen.")
    }

    var audioStreamLocalLabel: String {
        catalog.text("This Mac")
    }

    var audioStreamLocalActive: String {
        catalog.text("Active")
    }

    var audioStreamLocalMuted: String {
        catalog.text("Muted locally")
    }

    var audioStreamLocalHelp: String {
        catalog.text("Silences audio only on this Mac while keeping the PC audio stream running.")
    }

    var audioStreamFormatHelp: String {
        catalog.text("Auto picks stereo or surround to match your output device. Changes reconnect audio.")
    }

    var audioStreamCaptureSectionLabel: String {
        catalog.text("PC sound capture")
    }

    var audioStreamCaptureLocked: String {
        catalog.text("Locked by Satellite settings on the PC.")
    }

    var audioStreamCaptureHelpAuto: String {
        catalog.text("Auto prefers a virtual audio device so PC speakers stay quiet, falling back to shared speakers.")
    }

    var audioStreamCaptureHelpVirtual: String {
        catalog.text("Captures from a dedicated virtual audio device so sound plays only on the stream.")
    }

    var audioStreamCaptureHelpShared: String {
        catalog.text("Captures from the PC's default playback device while keeping local PC speakers active.")
    }

    // MARK: - Bitrate explanations & guide

    var audioStreamBringSoundHere: String {
        catalog.text("Bring sound here")
    }

    func bitrateSavedMbps(_ mbps: Int) -> String {
        catalog.format("%lld Mbps (Saved)", mbps)
    }

    var bitrateGuideShow: String {
        catalog.text("What each bitrate means")
    }

    var bitrateGuideHide: String {
        catalog.text("Hide bitrate guide")
    }

    func bitrateExplainAutoSatellite(_ ceilingMbps: Int, _ startMbps: Int, _ width: Int, _ height: Int, _ fps: Int) -> String {
        catalog.format(
            "Auto adapts from 2 to %lld Mbps (starts near %lld Mbps for %lldx%lld at %lld Hz), up to 150 Mbps.",
            ceilingMbps,
            startMbps,
            width,
            height,
            fps
        )
    }

    var bitrateExplainAutoMoonlight: String {
        catalog.text("Auto picks a fixed target bitrate from your resolution, frame rate, and codec.")
    }

    func bitrateExplainMoonlightManual(_ mbps: Int) -> String {
        catalog.format("%lld Mbps fixed target bitrate for this Moonlight PC.", mbps)
    }

    func bitrateExplainLowCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap for weak Wi-Fi or cellular links. Still adapts down to 2 Mbps.", mbps)
    }

    func bitrateExplainBusyWifiCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap for 720p to 1080p at 60 Hz on busy Wi-Fi. Still adapts down to 2 Mbps.", mbps)
    }

    func bitrateExplainStrongWifiCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap for 1080p at 120 Hz or 1440p at 60 Hz on strong Wi-Fi. Adapts down to 2 Mbps.", mbps)
    }

    func bitrateExplainFastNetworkCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap for 1440p at 120 to 144 Hz or 4K at 60 Hz on fast Wi-Fi or Ethernet.", mbps)
    }

    func bitrateExplainGigabitCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap matching Auto's ceiling for 4K at 120 Hz or HDR on Gigabit Ethernet.", mbps)
    }

    func bitrateExplainLanUltraCap(_ mbps: Int) -> String {
        catalog.format("%lld Mbps cap above Auto's 150 Mbps ceiling for 4K high refresh, HDR, or 4:4:4 over LAN.", mbps)
    }

    var bitrateGuideAutoLine: String {
        catalog.text("Auto: Adapts live from 2 to 150 Mbps by mode and network headroom (Moonlight picks a fixed target).")
    }

    var bitrateGuideLowLine: String {
        catalog.text("5 to 15 Mbps: Weak Wi-Fi or cellular cap.")
    }

    var bitrateGuideMidLine: String {
        catalog.text("20 to 50 Mbps: Busy to strong Wi-Fi cap for 1080p to 1440p.")
    }

    var bitrateGuideHighLine: String {
        catalog.text("65 to 150 Mbps: Fast Wi-Fi or Gigabit Ethernet cap for high-refresh 1440p or 4K.")
    }

    var bitrateGuideUltraLine: String {
        catalog.text("200 to 250 Mbps: Raises the cap above Auto's 150 Mbps ceiling for 4K, HDR, or 4:4:4 over LAN.")
    }
}

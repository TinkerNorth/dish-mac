// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// macOS Now Playing & Media Remote control integration for protocol-6 PC sound
// held alone in the background (D-91, D-94):
// - Active ONLY while holding PC sound alone (never while the Play window is
//   open here, and never for controller-only sessions).
// - Publishes `"PC sound"` by `"Dish"` (never the PC's name).
// - Pause/Stop writes `{"audio":"none"}` and leaves paused; Play writes
//   `{"audio":"self"}`.

import Foundation
import MediaPlayer

/// Playback state published to macOS Control Center / Now Playing.
package enum ScreenNowPlayingState: Equatable, Sendable {
    case inactive
    case playing(title: String)
    case paused(title: String)
}

/// Testable seam around `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
@MainActor
package protocol ScreenNowPlayingGateway: AnyObject {
    func update(
        state: ScreenNowPlayingState,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void
    )
}

/// Live `MediaPlayer` gateway registering Now Playing metadata and remote
/// Play/Pause commands for background PC sound alone.
@MainActor
package final class SystemScreenNowPlayingGateway: ScreenNowPlayingGateway {

    private var playTarget: Any?
    private var pauseTarget: Any?
    private var stopTarget: Any?
    private var toggleTarget: Any?
    private var onPlayHandler: (@MainActor () -> Void)?
    private var onPauseHandler: (@MainActor () -> Void)?
    private var isPlaying = false

    package init() {}

    package func update(
        state: ScreenNowPlayingState,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void
    ) {
        onPlayHandler = onPlay
        onPauseHandler = onPause

        let infoCenter = MPNowPlayingInfoCenter.default()
        switch state {
        case .inactive:
            isPlaying = false
            teardownCommands()
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
        case let .playing(title):
            isPlaying = true
            installCommandsIfNeeded()
            infoCenter.nowPlayingInfo = Self.infoDictionary(title: title, playing: true)
            infoCenter.playbackState = .playing
        case let .paused(title):
            isPlaying = false
            installCommandsIfNeeded()
            infoCenter.nowPlayingInfo = Self.infoDictionary(title: title, playing: false)
            infoCenter.playbackState = .paused
        }
    }

    private static func infoDictionary(title: String, playing: Bool) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Dish",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
    }

    private func installCommandsIfNeeded() {
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false

        guard playTarget == nil else { return }
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true

        playTarget = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPlayHandler?() }
            return .success
        }
        pauseTarget = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPauseHandler?() }
            return .success
        }
        stopTarget = center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPauseHandler?() }
            return .success
        }
        toggleTarget = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isPlaying {
                    onPauseHandler?()
                } else {
                    onPlayHandler?()
                }
            }
            return .success
        }
    }

    private func teardownCommands() {
        let center = MPRemoteCommandCenter.shared()
        if let target = playTarget {
            center.playCommand.removeTarget(target)
            playTarget = nil
        }
        if let target = pauseTarget {
            center.pauseCommand.removeTarget(target)
            pauseTarget = nil
        }
        if let target = stopTarget {
            center.stopCommand.removeTarget(target)
            stopTarget = nil
        }
        if let target = toggleTarget {
            center.togglePlayPauseCommand.removeTarget(target)
            toggleTarget = nil
        }
        center.playCommand.isEnabled = false
        center.pauseCommand.isEnabled = false
        center.stopCommand.isEnabled = false
        center.togglePlayPauseCommand.isEnabled = false
    }
}

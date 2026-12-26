// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Live `MediaPlayer` gateway registering Now Playing metadata, Dish glyph
// artwork, and remote Play/Pause commands for background PC sound alone (D-94).

import AppKit
import DishEngine
import Foundation
import MediaPlayer

/// Live `MediaPlayer` gateway registering Now Playing metadata and remote
/// Play/Pause commands for background PC sound alone.
@MainActor
final class SystemScreenNowPlayingGateway: ScreenNowPlayingGateway {

    private var playTarget: Any?
    private var pauseTarget: Any?
    private var stopTarget: Any?
    private var toggleTarget: Any?
    private var onPlayHandler: (@MainActor () -> Void)?
    private var onPauseHandler: (@MainActor () -> Void)?
    private let artwork: MPMediaItemArtwork
    private var isPlaying = false

    init(artwork: MPMediaItemArtwork = dishNowPlayingArtwork()) {
        self.artwork = artwork
    }

    func update(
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
            infoCenter.nowPlayingInfo = Self.infoDictionary(title: title, playing: true, artwork: artwork)
            infoCenter.playbackState = .playing
        case let .paused(title):
            isPlaying = false
            installCommandsIfNeeded()
            infoCenter.nowPlayingInfo = Self.infoDictionary(title: title, playing: false, artwork: artwork)
            infoCenter.playbackState = .paused
        }
    }

    static func infoDictionary(title: String, playing: Bool, artwork: MPMediaItemArtwork) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Dish",
            MPMediaItemPropertyArtwork: artwork,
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

/// Builds the Dish glyph `MPMediaItemArtwork` published to macOS Now Playing
/// while holding PC sound alone in the background (D-94).
func dishNowPlayingArtwork() -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: CGSize(width: 256, height: 256)) { size in
        renderDishGlyphImage(size: size)
    }
}

/// Renders the Dish brand silhouette on a dark card surface at any requested size.
func renderDishGlyphImage(size: CGSize) -> NSImage {
    let side = max(32, min(size.width, size.height))
    let canvasSize = CGSize(width: side, height: side)
    return NSImage(size: canvasSize, flipped: true) { rect in
        NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 1.0).setFill()
        NSBezierPath(roundedRect: rect, xRadius: side * 0.2, yRadius: side * 0.2).fill()

        let inset = side * 0.16
        let glyphSize = side - inset * 2
        let scale = glyphSize / 64.0
        let glyphColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        let highlightColor = NSColor(srgbRed: 0.95, green: 0.98, blue: 1.0, alpha: 1.0)

        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        ctx.saveGState()
        ctx.translateBy(x: inset, y: inset)

        glyphColor.setFill()
        NSBezierPath(
            roundedRect: CGRect(x: 14 * scale, y: 56 * scale, width: 36 * scale, height: 4 * scale),
            xRadius: 1 * scale,
            yRadius: 1 * scale
        ).fill()
        NSBezierPath(rect: CGRect(x: 30 * scale, y: 42 * scale, width: 4 * scale, height: 14 * scale)).fill()

        let pivot = CGPoint(x: 32 * scale, y: 28 * scale)
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: CGFloat(28.0 * .pi / 180.0))
        ctx.translateBy(x: -pivot.x, y: -pivot.y)

        NSBezierPath(ovalIn: CGRect(x: 8 * scale, y: 20 * scale, width: 48 * scale, height: 16 * scale)).fill()
        highlightColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: 14 * scale, y: 24 * scale, width: 36 * scale, height: 8 * scale)).fill()
        glyphColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: 29 * scale, y: 25 * scale, width: 6 * scale, height: 6 * scale)).fill()
        NSBezierPath(rect: CGRect(x: 30 * scale, y: 14 * scale, width: 4 * scale, height: 14 * scale)).fill()

        ctx.restoreGState()
        return true
    }
}

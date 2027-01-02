// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Coordinates clean-room Moonlight / Sunshine / Apollo / Vibepollo / Wolf /
// Punktfunk RTP video + RTP audio receivers directly into Dish's shared
// zero-lock `ScreenFrameMailbox` and `ScreenTelemetryStore` so Moonlight PCs
// drive the exact same Play Window, Telemetry HUD, and HDR10 pipeline as Satellite.

import CryptoKit
import DishCore
import Foundation

/// One active Moonlight RTP video + audio stream wired into `ScreenFrameMailbox`.
final class MoonlightMediaSession: Sendable {
    let hostId: String
    let address: String
    let frameMailbox: ScreenFrameMailbox
    let videoReceiver: MoonlightVideoReceiver?
    let audioReceiver: MoonlightAudioReceiver?
    let telemetryStore = ScreenTelemetryStore()

    init(
        hostId: String,
        address: String,
        ports: MoonlightStreamPorts,
        config: MoonlightStreamConfig,
        rikey: Data,
        rikeyId: Int32,
        frameMailbox: ScreenFrameMailbox,
        soundPlayer: ScreenAudioPlayerFactory,
        sendControl: @escaping @Sendable (Data) -> Void,
        onAudioOutputLost: @escaping @Sendable () -> Void = {}
    ) {
        self.hostId = hostId
        self.address = address
        self.frameMailbox = frameMailbox
        let videoKey = (config.encryptionFlags & MoonlightEncryptionFlags.video) != 0 ? SymmetricKey(data: rikey) : nil
        if let videoPort = ports.videoPort {
            videoReceiver = MoonlightVideoReceiver(
                config: MoonlightVideoReceiver.Config(
                    address: address,
                    port: videoPort,
                    pingPayload: ports.pingPayload,
                    codec: config.codec,
                    width: config.width,
                    height: config.height,
                    fps: config.fps,
                    initialHdr10: config.hdr10,
                    chroma444: config.chroma444,
                    packetSize: config.packetSize,
                    videoKey: videoKey
                ),
                frameMailbox: frameMailbox,
                telemetryStore: telemetryStore,
                sendControl: sendControl
            )
        } else {
            videoReceiver = nil
        }

        if let audioPort = ports.audioPort {
            audioReceiver = MoonlightAudioReceiver(
                config: MoonlightAudioReceiver.Config(
                    address: address,
                    port: audioPort,
                    pingPayload: ports.pingPayload,
                    channels: config.audioChannels,
                    rikey: rikey,
                    rikeyId: rikeyId,
                    encrypted: (config.encryptionFlags & MoonlightEncryptionFlags.audio) != 0
                ),
                audioPlayer: soundPlayer(config.audioChannels),
                onOutputLost: onAudioOutputLost
            )
        } else {
            audioReceiver = nil
        }
    }

    func start() {
        videoReceiver?.start()
        audioReceiver?.start()
    }

    func requestStop() {
        videoReceiver?.requestStop()
        audioReceiver?.requestStop()
    }

    func stop() {
        videoReceiver?.stop()
        audioReceiver?.stop()
    }

    func clearFrameMailbox() {
        frameMailbox.clear()
    }

    func setHdr10(_ enabled: Bool, metadata: MoonlightHdrMetadata? = nil) {
        videoReceiver?.setHdr10(enabled, metadata: metadata)
    }

    func setMuted(_ muted: Bool) {
        audioReceiver?.setMuted(muted)
    }

    var isMuted: Bool {
        audioReceiver?.isMuted ?? true
    }

    func telemetrySnapshot(rttMs: Double?) -> ScreenMediaTelemetry {
        let audioState: ScreenTelemetryAudioState = if audioReceiver == nil {
            .noSound
        } else if isMuted {
            .soundOff
        } else {
            .soundOn
        }
        return videoReceiver?.telemetrySnapshot(audioState: audioState, rttMs: rttMs)
            ?? ScreenMediaTelemetry(audioState: audioState)
    }

    func perStageTelemetrySnapshot(renderUs: Int, encoderName: String? = nil) -> ScreenTelemetrySnapshot {
        telemetryStore.snapshot(renderUs: renderUs, encoderName: encoderName)
    }
}

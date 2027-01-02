// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Security

/// Owns the local viewer identity (`viewerSocket`, `viewerSalt`, `viewerTagHex`),
/// single-open deduplication keys, active `ScreenMediaSession`, `ScreenFrameMailbox`,
/// and `ScreenDisplayWakeController` cleanly outside control-plane orchestration.
@MainActor
final class ScreenMediaLifecycleHost {

    let frameMailbox = ScreenFrameMailbox()
    let displayWake: ScreenDisplayWakeController
    private let soundPlayer: ScreenAudioPlayerFactory
    private let soundOutput: any AudioOutputInfoProviding

    private(set) var activeSession: ScreenMediaSession?
    private(set) var activeMediaConnectionId: String?

    private var viewerSocket: MediaUdpSocket?
    private var viewerSalt: Data?
    private var viewerTagHex: String?
    private var openedStreamKeys: Set<OpenedStreamKey> = []
    private var derivedStreamKeys: Set<OpenedStreamKey> = []
    private var openingStreamTasks: [OpenedStreamKey: Task<Void, Never>] = [:]

    init(hardware: ScreenHardware) {
        displayWake = ScreenDisplayWakeController(inhibitor: hardware.wakeInhibitor())
        soundPlayer = hardware.soundPlayer
        soundOutput = hardware.soundOutput
    }

    var heldViewerTagHex: String? {
        viewerTagHex
    }

    func ensureViewer() -> (socket: MediaUdpSocket, salt: Data, tagHex: String)? {
        if let socket = viewerSocket, let salt = viewerSalt, let tag = viewerTagHex {
            return (socket, salt, tag)
        }
        guard let socket = MediaUdpSocket() else { return nil }
        var bytes = [UInt8](repeating: 0, count: ScreenMediaConstants.saltBytes)
        let rc = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard rc == errSecSuccess else {
            socket.close()
            return nil
        }
        let salt = Data(bytes)
        let tagHex = MediaCrypto.viewerTagHex(viewerSalt: salt)
        viewerSocket = socket
        viewerSalt = salt
        viewerTagHex = tagHex
        return (socket, salt, tagHex)
    }

    func viewerDescriptor(metrics: ScreenDisplayMetrics) -> ScreenViewerDescriptor? {
        guard let viewer = ensureViewer() else { return nil }
        return ScreenViewerProbe.descriptor(
            port: viewer.socket.localPort,
            viewerSaltHex: hexEncodeLower(viewer.salt),
            displayWidth: metrics.width,
            displayHeight: metrics.height,
            refreshHz: metrics.refreshHz,
            displaySupportsHdr10: metrics.supportsHdr10,
            maxLuminanceNits: metrics.maxLuminanceNits,
            maxAudioChannels: soundOutput.maxOutputChannels()
        )
    }

    func matchingSelfOffer(state: ScreenStateResponse) -> ScreenStreamOffer? {
        guard let offer = state.stream,
              ScreenDecisions.offerMatchesViewer(offer, viewerTagHex: viewerTagHex),
              state.video == .selfDevice || state.audio.on == .selfDevice else
        {
            return nil
        }
        return offer
    }

    func stopMediaSession(closeSocket: Bool) {
        let retiringSession = activeSession
        activeSession = nil
        activeMediaConnectionId = nil
        displayWake.setReceivingPicture(false)
        var retiringSocket: MediaUdpSocket?
        if closeSocket {
            for task in openingStreamTasks.values {
                task.cancel()
            }
            openingStreamTasks.removeAll()
            retiringSocket = viewerSocket
            viewerSocket = nil
            viewerSalt = nil
            viewerTagHex = nil
            openedStreamKeys.removeAll()
            derivedStreamKeys.removeAll()
        }
        if let retiringSession {
            let socketToClose = retiringSocket
            retiringSession.stopAsync {
                socketToClose?.close()
            }
        } else if let retiringSocket {
            ScreenMediaSession.closeSocketAsync(retiringSocket)
        }
    }

    /// Direct UDP session startup from Protocol 8 `POST /api/screen/streams` HTTP 201 (`MS-MAC-01`).
    func openDirectSession(
        offer: ScreenStreamOffer,
        connectionId id: String,
        target: ScreenRestTarget,
        callbacks: ScreenMediaCallbacks
    ) -> ScreenMediaSession? {
        let streamKey = OpenedStreamKey(connectionId: id, streamId: offer.id)
        guard !derivedStreamKeys.contains(streamKey), let viewer = ensureViewer() else { return nil }
        openedStreamKeys.insert(streamKey)
        derivedStreamKeys.insert(streamKey)
        stopMediaSession(closeSocket: false)
        guard let session = ScreenMediaSession(
            offer: offer,
            hostAddress: target.ip,
            pairingKeyData: target.pairingKeyData,
            viewerSalt: viewer.salt,
            socket: viewer.socket,
            frameMailbox: frameMailbox,
            audioPlayerFactory: soundPlayer,
            callbacks: callbacks
        ) else {
            return nil
        }
        activate(session, offer: offer, connectionId: id)
        return session
    }

    /// Coalesced single-open startup for Protocol 6/7 offers arriving via concurrent REST + `0x0018`.
    func ensureOpenedSession(
        offer: ScreenStreamOffer,
        connectionId id: String,
        open: @escaping @MainActor (OpenedStreamKey) async -> Void
    ) async {
        let streamKey = OpenedStreamKey(connectionId: id, streamId: offer.id)
        if let inFlight = openingStreamTasks[streamKey] {
            await inFlight.value
            return
        }
        guard !openedStreamKeys.contains(streamKey) else { return }
        openedStreamKeys.insert(streamKey)
        let task = Task { @MainActor [weak self] in
            await open(streamKey)
            self?.openingStreamTasks.removeValue(forKey: streamKey)
        }
        openingStreamTasks[streamKey] = task
        await task.value
    }

    func finishOpeningSession(
        offer: ScreenStreamOffer,
        connectionId id: String,
        streamKey: OpenedStreamKey,
        target: ScreenRestTarget,
        callbacks: ScreenMediaCallbacks
    ) -> ScreenMediaSession? {
        guard !derivedStreamKeys.contains(streamKey), let viewer = ensureViewer() else { return nil }
        derivedStreamKeys.insert(streamKey)
        stopMediaSession(closeSocket: false)
        guard let session = ScreenMediaSession(
            offer: offer,
            hostAddress: target.ip,
            pairingKeyData: target.pairingKeyData,
            viewerSalt: viewer.salt,
            socket: viewer.socket,
            frameMailbox: frameMailbox,
            audioPlayerFactory: soundPlayer,
            callbacks: callbacks
        ) else {
            return nil
        }
        activate(session, offer: offer, connectionId: id)
        return session
    }

    func updateExistingSession(_ live: ScreenMediaSession, offer: ScreenStreamOffer) {
        live.updateTracks(
            video: offer.video,
            audioEnabled: offer.audio != nil,
            audioChannels: offer.audio?.channels ?? ScreenMediaConstants.audioChannels,
            captureStrategy: offer.captureStrategy
        )
        displayWake.setReceivingPicture(offer.video != nil)
    }

    func setLocalAudioMuted(_ muted: Bool) {
        activeSession?.setLocalAudioMuted(muted)
    }

    func perStageTelemetrySnapshot(activeSnap: PcScreenSnapshot?) -> ScreenTelemetrySnapshot {
        let stream = activeSnap?.state?.stream
        let pipeline = activeSnap?.access.hostPipeline
        let encoderName = stream?.telemetry?.encoderName ?? pipeline?.encoderName
        var snap = activeSession?.perStageTelemetrySnapshot(encoderName: encoderName) ?? ScreenTelemetrySnapshot()
        if snap.displayMode == nil {
            snap.displayMode = stream?.telemetry?.displayMode ?? stream?.video?.displayMode ?? pipeline?.strategyActive
        }
        if snap.strategyActive == nil {
            snap.strategyActive = stream?.telemetry?.strategyActive ?? pipeline?.strategyActive
        }
        if snap.soundStrategyActive == nil {
            snap.soundStrategyActive = stream?.telemetry?.soundStrategyActive
                ?? stream?.audio?.soundStrategy
                ?? pipeline?.soundStrategyActive
        }
        if !snap.softwareEncoder {
            snap.softwareEncoder = stream?.telemetry?.softwareEncoder ?? pipeline?.softwareEncoder ?? false
        }
        return snap
    }

    private func activate(_ session: ScreenMediaSession, offer: ScreenStreamOffer, connectionId id: String) {
        activeSession = session
        activeMediaConnectionId = id
        displayWake.setReceivingPicture(offer.video != nil)
        session.startAsync()
    }
}

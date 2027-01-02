// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Reducer effect execution, `/launch`/`/resume`, RTSP/control/media attach,
/// renegotiation, quit, and unilateral forget on `MoonlightSessionOrchestrator`.
extension MoonlightSessionOrchestrator {

    func run(_ effects: [MoonlightSessionEffect], on conn: MoonlightConnection) async {
        for effect in effects {
            await perform(effect, on: conn)
        }
    }

    func quitNow(_ host: MoonlightHost) async {
        guard let manager else { return }
        if let conn = manager.connections[host.id] {
            state.attempts[host.id]?.launched = false
            for pad in conn.pads {
                _ = conn.releasePad(pad.slotId)
            }
            await run(conn.apply(.stopRequested), on: conn)
        }
        _ = await cancelHostApp(host)
        manager.publishSessionHosts()
        manager.events.send(.appCloseRequested(host))
    }

    func cancelHostApp(_ host: MoonlightHost) async -> Bool {
        guard let manager else { return false }
        let reply = await gateway.getSecure(
            MoonlightUrls.cancel(host.endpoint, uniqueId: manager.uniqueId, nonce: nonce()),
            hostId: host.id
        )
        return reply.ok && MoonlightXml.status(reply.body)?.ok != false
    }

    func forgetNow(_ id: String) async {
        guard let manager else { return }
        manager.bumpEpoch(for: id)
        let host = manager.hostFor(id)
        if let conn = manager.connections[id] {
            let live = conn.isStreaming
            state.attempts[id]?.launched = false
            for pad in conn.pads {
                _ = conn.releasePad(pad.slotId)
            }
            await run(conn.apply(.stopRequested), on: conn)
            if live, let host {
                _ = await cancelHostApp(host)
            }
        }
        store.removeHost(id: id)
        for binding in store.bindings(forHost: id) {
            store.removeBinding(slotId: binding.slotId)
        }
        gateway.forgetPin(hostId: id)
        manager.clearForgottenHostState(id)
        state.attempts.removeValue(forKey: id)?.wipeKey()
        manager.bumpEpoch(for: id)
        manager.memory.publishRemembered()
        manager.publishSessionHosts()
    }

    func renegotiateHostStream(_ conn: MoonlightConnection, host: MoonlightHost, pads: [MoonlightPadRequest]) async {
        let priorAppId = state.attempts[host.id]?.appId ?? conn.sessionAppId ?? ""
        let priorAppName = state.attempts[host.id]?.appName ?? conn.sessionAppName ?? ""
        let desiredAppId = store.host(id: host.id)?.lastAppId ?? ""
        let isAppSwitch = !desiredAppId.isEmpty && !priorAppId.isEmpty && desiredAppId != priorAppId

        if isAppSwitch {
            if conn.hasSession {
                state.attempts[host.id]?.launched = false
                state.attempts[host.id]?.preserveAppOnTeardown = true
                await run(conn.apply(.stopRequested), on: conn)
                _ = await cancelHostApp(host)
            }
            placePads(conn, host, pads)
            state.attempts[host.id]?.wipeKey()
            state.attempts[host.id] = MoonlightSessionAttempt()
            await run(conn.apply(.startRequested), on: conn)
            return
        }

        if conn.hasSession {
            state.attempts[host.id]?.preserveAppOnTeardown = true
            await run(conn.apply(.stopRequested), on: conn)
        }
        placePads(conn, host, pads)
        let fresh = MoonlightSessionAttempt()
        fresh.preferResume = !priorAppId.isEmpty
        if !priorAppId.isEmpty {
            fresh.appId = priorAppId
            fresh.appName = priorAppName
            fresh.rikey = random(Self.rikeyLength)
            fresh.rikeyId = Self.rikeyId(from: random(4))
        }
        state.attempts[host.id]?.wipeKey()
        state.attempts[host.id] = fresh
        await run(conn.apply(.startRequested), on: conn)
    }

    func attachScreenMediaIfPending(_ conn: MoonlightConnection) {
        guard conn.id == state.activeScreenHostId,
              conn.mediaSession == nil,
              let config = state.pendingScreenConfig,
              let mailbox = state.pendingScreenMailbox,
              let attempt = state.attempts[conn.id],
              let ports = attempt.rtsp?.negotiated else { return }
        let controlSession = attempt.session
        let media = MoonlightMediaSession(
            hostId: conn.id,
            address: attempt.resolvedAddress ?? conn.host.address,
            ports: ports,
            config: config,
            rikey: attempt.rikey,
            rikeyId: attempt.rikeyId,
            frameMailbox: mailbox,
            soundPlayer: edges.soundPlayer,
            sendControl: { plaintext in controlSession?.sendControlPlaintextDeferred(plaintext) }
        )
        conn.attachMediaSession(media)
    }

    static func rikeyId(from bytes: Data) -> Int32 {
        var value: UInt32 = 0
        for (index, byte) in bytes.prefix(4).enumerated() {
            value |= UInt32(byte) << (8 * UInt32(index))
        }
        return Int32(bitPattern: value)
    }

    // MARK: - Effect dispatch

    private func perform(_ effect: MoonlightSessionEffect, on conn: MoonlightConnection) async {
        switch effect {
        case .fetchServerInfo:
            let ev = await serverInfoEvent(conn)
            await run(conn.apply(ev), on: conn)
        case .sendLaunch:
            let ev = await launchEvent(conn)
            await run(conn.apply(ev), on: conn)
        case .openRtsp:
            await run(conn.apply(.rtspReady), on: conn)
        case let .sendRtsp(step):
            let cfg = (conn.id == state.activeScreenHostId ? state.pendingScreenConfig : nil) ?? MoonlightStreamConfig()
            let ok = await state.attempts[conn.id]?.rtsp?.perform(step, config: cfg) ?? false
            await run(conn.apply(ok ? .rtspStepOk : .rtspFailed), on: conn)
        case .connectControl:
            let ev = await connectControl(conn)
            await run(conn.apply(ev), on: conn)
        case .startStreaming:
            startStreaming(conn)
        case .sendTermination:
            conn.sendTermination()
        case .teardown:
            await teardown(conn)
        case .notifyFailure:
            notifyFailure(conn)
        }
    }

    private func serverInfoEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        guard let manager else { return .serverInfoFailed }
        let host = conn.host
        let probe = await manager.prober.probe(host)
        state.attempts[host.id]?.probe = probe
        let remembered = store.host(id: host.id).map { $0.paired || $0.refused } ?? false
        switch probe.trust {
        case .paired: return .serverInfoOk(paired: true, remembered: remembered, identityChanged: false)
        case .replaced: return .serverInfoOk(paired: true, remembered: true, identityChanged: true)
        case .trustLost: return .serverInfoOk(paired: false, remembered: true, identityChanged: false)
        case .notPaired: return .serverInfoOk(paired: false, remembered: false, identityChanged: false)
        case .unreachable, .remembered, .checking: return .serverInfoFailed
        }
    }

    private func launchEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        guard let manager else { return .launchFailed }
        let host = conn.host
        guard let attempt = state.attempts[host.id] else { return .launchFailed }
        if attempt.appId.isEmpty, let refusal = settleApp(attempt, host: host) {
            return refusal
        }
        let launch = makeLaunchRequest(attempt: attempt, hostId: host.id)
        if attempt.preferResume, !conn.machine.resuming {
            let resumeReply = await gateway.getSecure(
                MoonlightUrls.resume(host.endpoint, uniqueId: manager.uniqueId, launch: launch, nonce: nonce()),
                hostId: host.id
            )
            if applySuccessfulLaunchReply(resumeReply, attempt: attempt, host: host) {
                return .launchOk
            }
            attempt.preferResume = false
        }
        let request = conn.machine.resuming
            ? MoonlightUrls.resume(host.endpoint, uniqueId: manager.uniqueId, launch: launch, nonce: nonce())
            : MoonlightUrls.launch(host.endpoint, uniqueId: manager.uniqueId, launch: launch, nonce: nonce())
        let reply = await gateway.getSecure(request, hostId: host.id)
        if applySuccessfulLaunchReply(reply, attempt: attempt, host: host) {
            return .launchOk
        }
        if let status = MoonlightXml.status(reply.body), status.appAlreadyRunning {
            return .launchBusy(resumable: status.resume)
        }
        return .launchFailed
    }

    private func makeLaunchRequest(attempt: MoonlightSessionAttempt, hostId: String) -> MoonlightLaunchRequest {
        guard hostId == state.activeScreenHostId, let screenCfg = state.pendingScreenConfig else {
            return MoonlightLaunchRequest(appId: attempt.appId, rikey: attempt.rikey, rikeyId: attempt.rikeyId)
        }
        let mode = "\(screenCfg.width)x\(screenCfg.height)x\(screenCfg.fps)"
        return MoonlightLaunchRequest(
            appId: attempt.appId,
            rikey: attempt.rikey,
            rikeyId: attempt.rikeyId,
            mode: mode,
            surroundAudioInfo: MoonlightVendorDetector.surroundAudioInfo(channels: screenCfg.audioChannels),
            localAudioPlayMode: false,
            virtualDisplay: screenCfg.virtualDisplay,
            scaleFactor: screenCfg.virtualDisplay ? screenCfg.scaleFactor : nil,
            clientName: HostMachine.computerName(),
            hdrMode: screenCfg.hdr10,
            resumeMode: mode
        )
    }

    private func applySuccessfulLaunchReply(
        _ reply: MoonlightHttpReply,
        attempt: MoonlightSessionAttempt,
        host: MoonlightHost
    ) -> Bool {
        let status = MoonlightXml.status(reply.body)
        attempt.hostMessage = status?.message ?? ""
        let launched = MoonlightXml.launchReply(reply.body)
        guard reply.ok, status?.ok != false, let launched, launched.sessionUrl != nil || launched.launched else {
            return false
        }
        attempt.rtsp = edges.rtspClient(address: host.address, port: launched.rtspPort)
        attempt.launched = true
        return true
    }

    private func settleApp(_ attempt: MoonlightSessionAttempt, host: MoonlightHost) -> MoonlightSessionEvent? {
        let remembered = store.host(id: host.id)
        let pick = remembered?.lastAppId ?? ""
        let pickedName = (remembered?.lastAppName).flatMap { $0.isEmpty ? nil : $0 }
        let apps = attempt.probe.apps
        if !pick.isEmpty, attempt.probe.appsFetched, !apps.contains(where: { $0.id == pick }) {
            attempt.appName = pickedName ?? pick
            return .pickedAppRemoved
        }
        guard let appId = pick.isEmpty ? apps.first?.id : pick else { return .noAppsAvailable }
        attempt.appId = appId
        attempt.appName = pickedName ?? apps.first { $0.id == appId }?.title ?? ""
        attempt.rikey = random(Self.rikeyLength)
        attempt.rikeyId = Self.rikeyId(from: random(4))
        return nil
    }

    private func connectControl(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let host = conn.host
        guard let attempt = state.attempts[host.id], let ports = attempt.rtsp?.negotiated else { return .controlLost }
        let resolvedAddress: String
        if let cached = attempt.resolvedAddress {
            resolvedAddress = cached
        } else {
            guard let ip = await edges.resolveAddress(host.address) else { return .controlLost }
            attempt.resolvedAddress = ip
            resolvedAddress = ip
        }
        let pinger = edges.mediaPinger(address: resolvedAddress, ports: ports)
        pinger.start()
        attempt.pinger = pinger
        let session = await edges.connectControl(
            address: resolvedAddress,
            ports: ports,
            rikey: attempt.rikey,
            onEvent: { event in conn.receive(event) },
            onClosed: { conn.linkClosed() }
        )
        guard let session else {
            pinger.stop()
            attempt.pinger = nil
            return .controlLost
        }
        attempt.session = session
        return .controlConnected
    }

    private func startStreaming(_ conn: MoonlightConnection) {
        guard let manager else { return }
        let host = conn.host
        guard let attempt = state.attempts[host.id], let session = attempt.session else { return }
        conn.adopt(session: session, pinger: attempt.pinger, appId: attempt.appId, appName: attempt.appName)
        attachScreenMediaIfPending(conn)
        attempt.wentLive = true
        manager.memory.rememberPaired(host, appId: attempt.appId, appName: attempt.appName, paired: true)
        manager.publishSessionHosts()
    }

    private func teardown(_ conn: MoonlightConnection) async {
        let host = conn.host
        conn.teardown()
        defer { manager?.publishSessionHosts() }
        guard let attempt = state.attempts[host.id] else { return }
        attempt.session = nil
        attempt.pinger = nil
        attempt.rtsp = nil
        attempt.wipeKey()
        let handBack = !attempt.preserveAppOnTeardown && shouldHandBackApp(
            launched: attempt.launched,
            wentLive: attempt.wentLive,
            lastControllerLeft: attempt.lastPadLeftLive
        )
        attempt.preserveAppOnTeardown = false
        guard handBack else { return }
        attempt.launched = false
        _ = await cancelHostApp(host)
    }

    private func notifyFailure(_ conn: MoonlightConnection) {
        guard let manager, case let .failed(reason) = conn.phase else { return }
        let host = conn.host
        let attempt = state.attempts[host.id]
        switch reason {
        case .hostReplaced: manager.events.send(.hostReplaced(host))
        case .appAlreadyRunning: manager.events.send(.appAlreadyRunning(host: host, resumable: false))
        case .resumeFailed: manager.events.send(.rejoinRefused(host))
        case .launchRejected: manager.events.send(.launchRefused(host: host, message: attempt?.hostMessage ?? ""))
        case .rtspRejected, .controlLost: manager.events.send(.setupFailed(host))
        case .noApps: manager.events.send(.noAppsAvailable(host))
        case .appRemoved: manager.events.send(.appRemoved(host: host, appName: attempt?.appName ?? ""))
        case .hostEnded: manager.events.send(.endedByHost(host))
        case .unreachable, .notPaired, .trustLost, .dropped: break
        }
    }
}

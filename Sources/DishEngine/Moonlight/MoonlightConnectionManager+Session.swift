// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One attempt at a host's session, from the first probe to the teardown:
/// what the launch settled and minted, and where the stream stands.
final class MoonlightSessionAttempt {
    var probe = MoonlightProbe()
    var appId = ""
    var appName = ""
    var rikey = Data()
    var rikeyId: Int32 = 0
    var rtsp: MoonlightRtspStepping?
    var session: MoonlightLiveSession?
    var pinger: MoonlightMediaPinger?
    /// The host started an app on our behalf.
    var launched = false
    var wentLive = false
    /// The stop came from the last pad leaving a live session.
    var lastPadLeftLive = false
    /// Keep the remote game alive across a seamless `/resume` renegotiation (D-103).
    var preserveAppOnTeardown = false
    /// Start this attempt directly with `/resume` when reconfiguring a live session (D-103).
    var preferResume = false
    /// The host's own words on its last refusal.
    var hostMessage = ""
}

/// The session lifecycle: the bindings' desire converged onto one session
/// per host, and the reducer's effects run against the edges.
extension MoonlightConnectionManager {
    static let rikeyLength = 16

    /// Converge every host's session on the pads its bindings ask for: the
    /// only entry point into the lifecycle. A host that gains its first pad
    /// is launched, a host that keeps pads only gains and loses them on the
    /// live stream, and a host that loses its last pad is cancelled.
    func applyDesired(_ desired: [String: [MoonlightPadRequest]]) {
        self.desired = desired
        converge()
    }

    /// The retry behind every failed-session action: nothing about the
    /// bindings changed, only another attempt at what already is.
    /// Respects `userDisconnectedHostIds` unless explicitly cleared for a host.
    func retrySessions(hostId: String? = nil) {
        if let hostId {
            userDisconnectedHostIds.remove(hostId)
        }
        converge()
    }

    /// Clears explicit user-disconnect memory for one Moonlight host (MAC-P0-2 Wake-and-Play).
    func clearUserDisconnected(_ hostId: String) {
        userDisconnectedHostIds.remove(hostId)
    }

    /// Probes an offline/waking Moonlight host once to populate `hostFacts` and `hostApps`
    /// even when zero controllers are bound (MAC-P0-2).
    func refreshHostOnWake(_ hostId: String) async {
        userDisconnectedHostIds.remove(hostId)
        guard let host = hostFor(hostId) else { return }
        serialized { [weak self] in
            guard let self else { return }
            _ = await probe(host)
            publishSessionHosts()
        }
        await awaitQuiet()
    }

    /// Explicit user reconnect for one Moonlight host: clears disconnect memory, probes idle
    /// hosts with 0 bound controllers so app lists refresh, and converges active sessions.
    func reconnectHost(_ hostId: String) {
        userDisconnectedHostIds.remove(hostId)
        let hasPads = !(desired[hostId]?.isEmpty ?? true)
        if !hasPads, activeScreenHostId != hostId, let host = hostFor(hostId) {
            serialized { [weak self] in
                guard let self else { return }
                _ = await probe(host)
                publishSessionHosts()
            }
            return
        }
        converge()
    }

    func converge() {
        let desired = desired
        serialized { [weak self] in await self?.convergeAll(desired) }
    }

    private func convergeAll(_ desired: [String: [MoonlightPadRequest]]) async {
        var activeDesired = desired
        if let screenId = activeScreenHostId, activeDesired[screenId] == nil {
            activeDesired[screenId] = []
        }
        for (hostId, pads) in activeDesired.sorted(by: { $0.key < $1.key })
            where !pads.isEmpty || hostId == activeScreenHostId
        {
            await convergeHost(hostId, pads)
        }
        let wanted = Set(activeDesired.filter { !$0.value.isEmpty || $0.key == activeScreenHostId }.keys)
        for hostId in connections.keys.sorted() where !wanted.contains(hostId) {
            await releaseHost(hostId)
        }
        publishSessionHosts()
    }

    private func convergeHost(_ hostId: String, _ pads: [MoonlightPadRequest]) async {
        guard !userDisconnectedHostIds.contains(hostId), let host = hostFor(hostId) else { return }
        let conn = findOrCreate(host)
        conn.updateHost(host)
        let wanted = Set(pads.map(\.slotId))
        for pad in conn.pads where !wanted.contains(pad.slotId) {
            _ = conn.releasePad(pad.slotId)
        }
        let wantedCount = hostId == activeScreenHostId ? max(1, wanted.count) : wanted.count
        if pendingRenegotiateHostId == hostId, hostId == activeScreenHostId {
            pendingRenegotiateHostId = nil
            await renegotiateHostStream(conn, host: host, pads: pads)
            return
        }
        switch moonlightConverge(phase: conn.phase, wantedPads: wantedCount) {
        case .wait:
            break
        case .open:
            placePads(conn, host, pads)
            await openStream(conn, host)
        case .announce:
            placePads(conn, host, pads)
            attachScreenMediaIfPending(conn)
        case .release, .cancel:
            await releaseHost(hostId)
        }
    }

    /// Every requested pad placed. A held pad asked for as another pad
    /// (another type, or motion bits it was not announced with) is
    /// re-announced; one that finds no room is the user's to hear about.
    func placePads(_ conn: MoonlightConnection, _ host: MoonlightHost, _ pads: [MoonlightPadRequest]) {
        for pad in pads {
            switch MoonlightPadRules.placement(held: conn.pad(for: pad.slotId)?.announced, wanted: pad.announced) {
            case .acquire:
                if conn.acquirePad(pad.slotId, as: pad.announced) == nil {
                    events.send(.hostFull(host))
                }
            case .reannounce:
                _ = conn.reannouncePad(pad.slotId, as: pad.announced)
            case .keep:
                break
            }
        }
    }

    /// The last pad left: the session is stopped, and a live one hands its app back.
    private func releaseHost(_ hostId: String) async {
        guard let conn = connections[hostId] else { return }
        attempts[hostId]?.lastPadLeftLive = conn.isStreaming
        for pad in conn.pads {
            _ = conn.releasePad(pad.slotId)
        }
        await run(conn.apply(.stopRequested), on: conn)
    }

    /// Stop a host's session for the user and remember that the user explicitly
    /// disconnected it so wake or unrelated refreshes never silently reconnect it.
    func disconnect(hostId: String) {
        userDisconnectedHostIds.insert(hostId)
        if activeScreenHostId == hostId {
            activeScreenHostId = nil
            pendingScreenConfig = nil
            pendingScreenMailbox = nil
        }
        stopSessionOnly(hostId: hostId)
    }

    private func stopSessionOnly(hostId: String) {
        serialized { [weak self] in
            guard let self, let conn = connections[hostId] else { return }
            await run(conn.apply(.stopRequested), on: conn)
            publishSessionHosts()
        }
    }

    /// Stops and removes a host connection whose stable ID is being migrated,
    /// ensuring the in-flight stream receives `.stopRequested` even after the
    /// old key is removed from `connections`.
    func stopAndDropConnection(hostId: String) {
        userDisconnectedHostIds.remove(hostId)
        guard let oldConn = connections.removeValue(forKey: hostId) else { return }
        serialized { [weak self] in
            guard let self else { return }
            await run(oldConn.apply(.stopRequested), on: oldConn)
            publishSessionHosts()
        }
    }

    /// The machine is about to sleep: every session stops cleanly WITHOUT marking
    /// `userDisconnectedHostIds`, so wake resumes previously active sessions while
    /// leaving user-disconnected hosts disconnected.
    func stopSessionsForSleep() {
        for hostId in connections.keys.sorted() {
            stopSessionOnly(hostId: hostId)
        }
    }

    /// Tell the host to end the app it runs: the protocol's own way out of
    /// "an app is already running" when the host will not resume it for us.
    /// /cancel answers 200 whether or not anything ran, so nothing is believed from it.
    func quitHostApp(_ host: MoonlightHost) {
        serialized { [weak self] in await self?.quitNow(host) }
    }

    func quitNow(_ host: MoonlightHost) async {
        if let conn = connections[host.id] {
            attempts[host.id]?.launched = false
            for pad in conn.pads {
                _ = conn.releasePad(pad.slotId)
            }
            await run(conn.apply(.stopRequested), on: conn)
        }
        _ = await cancelHostApp(host)
        publishSessionHosts()
        events.send(.appCloseRequested(host))
    }

    func cancelHostApp(_ host: MoonlightHost) async -> Bool {
        let reply = await gateway.getSecure(MoonlightUrls.cancel(host.endpoint, uniqueId: uniqueId, nonce: nonce()), hostId: host.id)
        return reply.ok && MoonlightXml.status(reply.body)?.ok != false
    }

    // MARK: - The reducer's effects

    private func openStream(_ conn: MoonlightConnection, _ host: MoonlightHost) async {
        attempts[host.id] = MoonlightSessionAttempt()
        await run(conn.apply(.startRequested), on: conn)
    }

    /// Run the effects one reduction asked for, in order; each may raise the next event.
    func run(_ effects: [MoonlightSessionEffect], on conn: MoonlightConnection) async {
        for effect in effects {
            await perform(effect, on: conn)
        }
    }

    private func perform(_ effect: MoonlightSessionEffect, on conn: MoonlightConnection) async {
        switch effect {
        case .fetchServerInfo:
            let event = await serverInfoEvent(conn)
            await run(conn.apply(event), on: conn)
        case .sendLaunch:
            let event = await launchEvent(conn)
            await run(conn.apply(event), on: conn)
        case .openRtsp:
            // One connection per message: there is nothing to open ahead of the first.
            await run(conn.apply(.rtspReady), on: conn)
        case let .sendRtsp(step):
            let cfg = (conn.id == activeScreenHostId ? pendingScreenConfig : nil) ?? MoonlightStreamConfig()
            let ok = await attempts[conn.id]?.rtsp?.perform(step, config: cfg) ?? false
            await run(conn.apply(ok ? .rtspStepOk : .rtspFailed), on: conn)
        case .connectControl:
            let event = await connectControl(conn)
            await run(conn.apply(event), on: conn)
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

    /// The probe, re-run immediately before a session opens: the pairing is
    /// remembered trust, and the host may have dropped it or come back as
    /// another machine since anything last asked.
    private func serverInfoEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let host = conn.host
        let probe = await probe(host)
        attempts[host.id]?.probe = probe
        let remembered = store.host(id: host.id)?.paired == true
        switch probe.trust {
        case .paired: return .serverInfoOk(paired: true, remembered: remembered, identityChanged: false)
        case .replaced: return .serverInfoOk(paired: true, remembered: true, identityChanged: true)
        case .trustLost: return .serverInfoOk(paired: false, remembered: true, identityChanged: false)
        case .notPaired: return .serverInfoOk(paired: false, remembered: false, identityChanged: false)
        case .unreachable, .remembered, .checking: return .serverInfoFailed
        }
    }

    /// The app settled once per attempt, then /launch, or /resume once the
    /// host offered it. A MOONLIGHT HOST REFUSES IN THE BODY, NOT IN THE
    /// STATUS LINE: a second /launch is answered HTTP 200 with status_code
    /// 400 and "An app is already running on this host".
    private func launchEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let host = conn.host
        guard let attempt = attempts[host.id] else { return .launchFailed }
        if attempt.appId.isEmpty, let refusal = settleApp(attempt, host: host) {
            return refusal
        }
        let screenCfg = (host.id == activeScreenHostId) ? pendingScreenConfig : nil
        let launch = if let screenCfg {
            MoonlightLaunchRequest(
                appId: attempt.appId,
                rikey: attempt.rikey,
                rikeyId: attempt.rikeyId,
                mode: "\(screenCfg.width)x\(screenCfg.height)x\(screenCfg.fps)",
                surroundAudioInfo: MoonlightVendorDetector.surroundAudioInfo(channels: screenCfg.audioChannels),
                localAudioPlayMode: false,
                virtualDisplay: screenCfg.virtualDisplay,
                scaleFactor: screenCfg.virtualDisplay ? screenCfg.scaleFactor : nil,
                clientName: Host.current().localizedName,
                hdrMode: screenCfg.hdr10,
                resumeMode: "\(screenCfg.width)x\(screenCfg.height)x\(screenCfg.fps)"
            )
        } else {
            MoonlightLaunchRequest(appId: attempt.appId, rikey: attempt.rikey, rikeyId: attempt.rikeyId)
        }
        if attempt.preferResume, !conn.machine.resuming {
            let resumeReply = await gateway.getSecure(
                MoonlightUrls.resume(host.endpoint, uniqueId: uniqueId, launch: launch, nonce: nonce()),
                hostId: host.id
            )
            if applySuccessfulLaunchReply(resumeReply, attempt: attempt, host: host) {
                return .launchOk
            }
            // Optimistic `/resume` failed during reconfiguration: fall back cleanly to `/launch`.
            attempt.preferResume = false
        }
        let request = conn.machine.resuming
            ? MoonlightUrls.resume(host.endpoint, uniqueId: uniqueId, launch: launch, nonce: nonce())
            : MoonlightUrls.launch(host.endpoint, uniqueId: uniqueId, launch: launch, nonce: nonce())
        let reply = await gateway.getSecure(request, hostId: host.id)
        if applySuccessfulLaunchReply(reply, attempt: attempt, host: host) {
            return .launchOk
        }
        if let status = MoonlightXml.status(reply.body), status.appAlreadyRunning {
            return .launchBusy(resumable: status.resume)
        }
        return .launchFailed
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

    /// The remembered pick, else the first app the host lists, with the keys
    /// minted; nil once settled, else why nothing can launch. A pick the host
    /// no longer lists launches nothing and stays the pick: it is the user's
    /// to change.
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

    /// Four random bytes read little-endian as a signed number, as real clients send it.
    static func rikeyId(from bytes: Data) -> Int32 {
        var value: UInt32 = 0
        for (index, byte) in bytes.prefix(4).enumerated() {
            value |= UInt32(byte) << (8 * UInt32(index))
        }
        return Int32(bitPattern: value)
    }

    /// The media ports pinged before the control channel, not after: the host
    /// counts its initial-ping deadline from its own session start.
    private func connectControl(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let host = conn.host
        guard let attempt = attempts[host.id], let ports = attempt.rtsp?.negotiated else { return .controlLost }
        let pinger = edges.mediaPinger(address: host.address, ports: ports)
        pinger.start()
        attempt.pinger = pinger
        let session = await edges.connectControl(
            address: host.address,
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
        let host = conn.host
        guard let attempt = attempts[host.id], let session = attempt.session else { return }
        conn.adopt(session: session, pinger: attempt.pinger, appId: attempt.appId, appName: attempt.appName)
        attachScreenMediaIfPending(conn)
        attempt.wentLive = true
        rememberPaired(host, appId: attempt.appId, appName: attempt.appName, paired: true)
        publishSessionHosts()
    }

    private func attachScreenMediaIfPending(_ conn: MoonlightConnection) {
        guard conn.id == activeScreenHostId,
              conn.mediaSession == nil,
              let config = pendingScreenConfig,
              let mailbox = pendingScreenMailbox,
              let attempt = attempts[conn.id],
              let ports = attempt.rtsp?.negotiated else { return }
        let controlSession = attempt.session
        let media = MoonlightMediaSession(
            hostId: conn.id,
            address: conn.host.address,
            ports: ports,
            config: config,
            rikey: attempt.rikey,
            rikeyId: attempt.rikeyId,
            frameMailbox: mailbox,
            sendControl: { plaintext in
                controlSession?.sendControlPlaintext(plaintext)
            }
        )
        conn.attachMediaSession(media)
    }

    /// The clocks, the pings and the session stopped. The app is handed back
    /// when the host started it for us and nobody rides it: a setup that
    /// failed after the launch, or the last pad leaving a live session. A
    /// drop, or the host's own ending, leaves the app alone: a drop is as
    /// likely a blip as an end, and closing somebody's game is worse than
    /// the tidying is worth.
    private func teardown(_ conn: MoonlightConnection) async {
        let host = conn.host
        conn.teardown()
        defer { publishSessionHosts() }
        guard let attempt = attempts[host.id] else { return }
        attempt.session = nil
        attempt.pinger = nil
        attempt.rtsp = nil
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

    /// Which refusal the failure is, for the user; the trust verdicts the row already shows, and a drop, say nothing more.
    private func notifyFailure(_ conn: MoonlightConnection) {
        let host = conn.host
        guard case let .failed(reason) = conn.phase else { return }
        let attempt = attempts[host.id]
        switch reason {
        case .hostReplaced: events.send(.hostReplaced(host))
        case .appAlreadyRunning: events.send(.appAlreadyRunning(host: host, resumable: false))
        case .resumeFailed: events.send(.rejoinRefused(host))
        case .launchRejected: events.send(.launchRefused(host: host, message: attempt?.hostMessage ?? ""))
        case .rtspRejected, .controlLost: events.send(.setupFailed(host))
        case .noApps: events.send(.noAppsAvailable(host))
        case .appRemoved: events.send(.appRemoved(host: host, appName: attempt?.appName ?? ""))
        case .hostEnded: events.send(.endedByHost(host))
        case .unreachable, .notPaired, .trustLost, .dropped: break
        }
    }
}

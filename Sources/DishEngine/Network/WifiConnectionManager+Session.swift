// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

extension WifiConnectionManager {

    /// The session PUT's grant, decoded as far as the control plane needs:
    /// the connection id and the HKDF inputs.
    struct SessionGrant: Equatable {
        let connectionId: String
        let tokenHex: String
        let saltHex: String
    }

    /// How a session PUT response is acted on.
    enum OpenOutcome: Equatable {
        case unauthorized
        /// 409 with the satellite's range (0 for a bound the body lacked).
        case versionMismatch(supported: Int, supportedMin: Int)
        case refused
        case granted(SessionGrant)
    }

    /// Classify a session PUT response. The terminal 401 and the 409 come
    /// first; a reachable reply with the three grant fields is a grant;
    /// anything else is a refusal.
    nonisolated static func classifyOpen(_ resp: SessionResponse) -> OpenOutcome {
        let unauthorized = resp.unauthorized || resp.verdict == .unauthorized
        if unauthorized {
            return .unauthorized
        }
        if resp.verdict == .versionMismatch {
            return .versionMismatch(supported: resp.supportedProtocol, supportedMin: resp.supportedProtocolMin)
        }
        guard resp.reachable,
              let connectionId = resp.connectionId,
              let tokenHex = resp.token,
              let saltHex = resp.sessionSalt else { return .refused }
        return .granted(SessionGrant(connectionId: connectionId, tokenHex: tokenHex, saltHex: saltHex))
    }

    /// Derive the session key from a grant's token and salt hex:
    /// `HKDF-SHA256(pairingKey, sessionSalt, "satellite-session-v1" || token)`.
    /// Accepts both 8-byte (Protocol 1-6) and 32-byte (Protocol 7+) salts.
    nonisolated static func sessionMaterial(
        tokenHex: String,
        saltHex: String,
        pairingKey: Data
    ) -> (token: UInt32, key: SymmetricKey)? {
        guard let tokenData = hexToBytes(tokenHex), tokenData.count == 4,
              let saltData = hexToBytes(saltHex),
              saltData.count == ProtocolConstants.sessionSaltSize
              || saltData.count == ProtocolConstants.sessionSaltSizeV7 else { return nil }
        let token = tokenData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let key = SessionCrypto.deriveSessionKey(pairingKey: pairingKey, salt: saltData, token: token)
        return (token, key)
    }

    // MARK: - Open

    /// One declarative `PUT /api/connections` with the whole desired
    /// controller set, then the HKDF key handoff to a fresh UDP client. The
    /// pairing key never reaches the data plane.
    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        let id = WifiConnection.idFor(server)
        guard conn.state == .linking, let session = conn.localSessionId else { return }
        let key = await pairingKeyData(for: id)
        guard conn.localSessionId == session else { return }
        guard let pairingKey = key else {
            failOpenWithoutKey(conn, id: id, intent: intent)
            return
        }
        await readCatalogIfUnread(id: id, server: server)
        await readCapabilitiesIfUnread(id: id, server: server, session: session)
        guard conn.localSessionId == session, conn.state == .linking else { return }
        refreshControllerTypes(conn, id: id)
        let slots = submittedSlots(on: conn)
        let offered = conn.offeredProtocolVersion
        let resp = await putSession(
            server: server,
            pairingKey: pairingKey,
            controllers: slots.map(\.descriptor),
            protocolVersion: offered,
            mouseControl: conn.wantsMouseControl,
            screen: conn.wantsScreen
        )
        guard conn.localSessionId == session, conn.state == .linking else { return }
        switch Self.classifyOpen(resp) {
        case .unauthorized:
            handleTerminalAuth(id, loud: intent == .userInitiated)
        case let .versionMismatch(supported, supportedMin):
            if lowerOfferOrFail(conn, intent: intent, offered: offered, supported: supported, supportedMin: supportedMin) {
                await openSession(conn: conn, server: server, intent: intent)
            }
        case .refused:
            failRefusedOpen(conn, server: server, id: id, intent: intent, httpStatus: resp.httpStatus, detail: resp.error)
        case let .granted(grant):
            let opened = OpenedSession(grant: grant, response: resp, sent: slots, session: session)
            await adoptGrant(opened, conn: conn, server: server, pairingKey: pairingKey, intent: intent)
        }
    }

    private func putSession(
        server: DiscoveredServer,
        pairingKey: Data,
        controllers: [ControllerDescriptor],
        protocolVersion: Int,
        mouseControl: Bool,
        screen: Bool
    ) async -> SessionResponse {
        let proof = SessionCrypto.hmacProofHex(pairingKey: pairingKey, deviceId: deviceId)
        let speaksV7 = ProtocolConstants.settledSpeaksV7(protocolVersion)
        return await http.putSession(
            ip: server.ip,
            port: server.httpPort,
            deviceId: deviceId,
            deviceName: deviceName,
            hmacProof: proof,
            controllers: controllers,
            protocolVersion: protocolVersion,
            mouseControl: mouseControl,
            keyboardControl: speaksV7,
            clipboard: speaksV7,
            screen: screen
        )
    }

    // MARK: - Version negotiation (contract §Versioning)

    /// What a 409's range leaves of an attempt.
    enum OfferStep: Equatable {
        /// The lower offer now stored on the connection may go on.
        case retryLower
        /// The attempt is over and the row's chip says which end must update.
        case failed(ConnectionFailure)
    }

    /// Reads a 409's range against the version this request actually offered.
    /// A satellite that repeats a range it already rejected us at cannot lower
    /// the offer further and reads as unreadable; a sibling request that
    /// offered a higher version before another path lowered the connection's
    /// offer still retries at the lowered version.
    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> OfferStep {
        let outcome = settleRejected(supported: supported, supportedMin: supportedMin)
        if outcome.verdict == .retryLower, outcome.settledVersion < offered {
            if outcome.settledVersion < conn.offeredProtocolVersion {
                conn.setOfferedProtocolVersion(outcome.settledVersion)
            }
            return .retryLower
        }
        conn.setProtocolCompat(compatForOutcome(outcome))
        conn.markDisconnected()
        return .failed(Self.versionFailure(for: outcome.verdict))
    }

    /// True when the attempt may go on with the lower offer; false when it
    /// is over and the failure is reported.
    func lowerOfferOrFail(
        _ conn: WifiConnection,
        intent: ConnectIntent,
        offered: Int,
        supported: Int,
        supportedMin: Int
    ) -> Bool {
        switch settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) {
        case .retryLower:
            return true
        case let .failed(failure):
            emitFailureIfUserInitiated(intent, failure)
            return false
        }
    }

    /// The failure a 409 surfaces once the attempt is over.
    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        switch verdict {
        case .updateDish: .dishUpdateRequired
        case .updateSatellite: .satelliteUpdateRequired
        case .unusable, .retryLower, .settled: .protocolMismatch
        }
    }

    /// No usable key on disk: only a fresh user-initiated pair helps, so a
    /// silent attempt parks the row on "Needs pairing".
    private func failOpenWithoutKey(_ conn: WifiConnection, id: String, intent: ConnectIntent) {
        conn.markDisconnected()
        if intent != .userInitiated {
            markStale(id)
        }
        emitFailureIfUserInitiated(intent, .noSharedKey)
    }

    /// Down, moved or malformed. A TOFU mismatch aborted the handshake before
    /// any bytes flowed and is an identity problem no retry can outrun; a
    /// plain failure on a silent attempt re-enters the backoff curve.
    private func failRefusedOpen(
        _ conn: WifiConnection,
        server: DiscoveredServer,
        id: String,
        intent: ConnectIntent,
        httpStatus: Int,
        detail: String?
    ) {
        conn.markDisconnected()
        let identityChanged = pinMismatches.consume(server.ip)
        conn.setIdentityChanged(identityChanged)
        conn.setPcBusy(httpStatus == 503)
        if identityChanged {
            emitFailureIfUserInitiated(intent, .identityChanged)
        } else if intent == .userInitiated {
            events.send(.failure(.sessionRefused(detail: detail)))
        } else {
            scheduleRetry(id)
        }
    }

    /// A granted PUT and the descriptors it carried.
    struct OpenedSession {
        let grant: SessionGrant
        let response: SessionResponse
        let sent: [SubmittedSlot]
        let session: UUID
    }

    /// Derive the key, aim the socket, record the applied slots and go live.
    private func adoptGrant(
        _ opened: OpenedSession,
        conn: WifiConnection,
        server: DiscoveredServer,
        pairingKey: Data,
        intent: ConnectIntent
    ) async {
        let id = conn.id
        let grant = opened.grant
        let response = opened.response
        guard let material = Self.sessionMaterial(tokenHex: grant.tokenHex, saltHex: grant.saltHex, pairingKey: pairingKey),
              let udpPort = UInt16(exactly: server.udpPort) else
        {
            conn.markDisconnected()
            emitFailureIfUserInitiated(intent, .badSessionMaterial)
            return
        }
        // The SETTLED version, never the offer: a pre-versioning satellite
        // echoes 1 whatever was asked, and the 0x000C shape follows the echo.
        let negotiated = settleAccepted(echoedVersion: response.protocolVersion)
        let client = SatelliteClient()
        let aimed = client.setConnectionParams(
            host: server.ip,
            udpPort: udpPort,
            token: material.token,
            sessionKey: material.key,
            protocolVersion: negotiated.settledVersion
        )
        guard aimed else {
            conn.markDisconnected()
            if intent == .userInitiated {
                events.send(.failure(.sessionLinkFailed))
            } else {
                scheduleRetry(id)
            }
            return
        }
        conn.adoptProtocol(negotiated)
        conn.setMaxControllers(response.maxControllers)
        store.remember(server)
        clearStale(id)
        clearRetry(id)
        recordSlotOutcomes(response, sent: opened.sent, conn: conn)
        conn.setMouseControlGrant(response.mouseControl)
        conn.setKeyboardControlGrant(response.keyboardControl)
        conn.setClipboardGrant(response.clipboard)
        applyScreenGrantPersistence(response, conn: conn)
        await fetchCatalog(id: id, server: server)
        await fetchCapabilities(id: id, server: server, session: opened.session)
        guard conn.localSessionId == opened.session else { return }
        conn.markConnected(client: client, connectionId: grant.connectionId, epoch: response.epoch, hooks: makeHooks(id: id))
    }

    private func applyScreenGrantPersistence(_ response: SessionResponse, conn: WifiConnection) {
        conn.setScreenGrant(response.screen, present: response.screenPresent)
        if response.screenPresent {
            if response.screen.granted {
                store.markScreenGranted(for: conn.id)
            } else {
                store.markScreenRevoked(for: conn.id)
            }
        } else if conn.screenAccess.hostScreenPresent, !conn.screenAccess.hostScreenSupported {
            store.markScreenRevoked(for: conn.id)
        }
    }

    /// Each descriptor's type is resolved as a PUT is built, against the
    /// newest catalog and the user's pick, so a first contact already
    /// emulates every pad as itself: the type, and the catalog's word on
    /// that type's touchpad, which the descriptor's mode reads.
    func refreshControllerTypes(_ conn: WifiConnection, id: String) {
        let catalog = catalogs[id]
        let overrides = typeOverrides
        conn.editSlots { table in
            for (slotId, slot) in table.slots {
                let type = emulatedControllerType(
                    override: overrides.typeFor(SlotKey(connectionId: id, slotId: slotId)),
                    catalog: catalog,
                    family: slot.family
                )
                table.setControllerType(type, for: slotId)
                table.setTypeOffersDs4(typeOffersDs4Touchpad(in: catalog, type: type), for: slotId)
            }
        }
    }

    /// The probe is unauthenticated, so a satellite never probed is asked
    /// once before the first PUT: the descriptor's mouse rung reads it.
    private func readCapabilitiesIfUnread(id: String, server: DiscoveredServer, session: UUID) async {
        guard capabilities[id] == nil else { return }
        await fetchCapabilities(id: id, server: server, session: session)
    }

    /// The catalog is unauthenticated, so a satellite never seen before is
    /// asked once before the first PUT; the refresh after the grant keeps it
    /// current for the sessions that follow.
    private func readCatalogIfUnread(id: String, server: DiscoveredServer) async {
        guard catalogs[id] == nil else { return }
        await fetchCatalog(id: id, server: server)
    }

    func reportSlotNotApplied(_ slotId: String) {
        events.send(.failure(.controllerNotApplied))
        slotRegistrationFailed.send(slotId)
    }

    // MARK: - Catalog

    /// Best-effort: an empty catalog (unreachable or pre-catalog satellite) is
    /// not cached, so the bound-slot default stays on the legacy type.
    func fetchCatalog(id: String, server: DiscoveredServer) async {
        await cacheCatalog(http.getCatalog(ip: server.ip, port: server.httpPort), for: id)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        guard !catalog.controllerTypes.isEmpty else { return }
        catalogs[id] = catalog
    }

    /// The type a freshly bound pad is emulated as: the catalog type that
    /// emulates the pad's own family, else the first type offered, else the
    /// legacy Xbox target.
    func defaultControllerType(for id: String, family: PadFamily = .other) -> Int {
        preferredControllerType(in: catalogs[id], for: family)
    }

    /// The type a bound pad is emulated as: the user's pick for this binding,
    /// else the family's own type from the catalog.
    func resolveControllerType(for id: String, slotId: String, family: PadFamily) -> Int {
        emulatedControllerType(
            override: typeOverrides.typeFor(SlotKey(connectionId: id, slotId: slotId)),
            catalog: catalogs[id],
            family: family
        )
    }

    // MARK: - Capabilities probe

    /// Best-effort, like the catalog: an unreachable or pre-probe satellite
    /// leaves no entry. A reply belongs to the session that requested it,
    /// including the probes before the first client is live.
    private func fetchCapabilities(id: String, server: DiscoveredServer, session: UUID) async {
        guard connections[id]?.localSessionId == session else { return }
        let probe = await http.getCapabilities(ip: server.ip, port: server.httpPort)
        cacheCapabilities(probe, for: id, session: session)
    }

    func refreshCapabilitiesForLiveSession(_ conn: WifiConnection) {
        guard conn.hasLiveSession, let session = conn.localSessionId else { return }
        let id = conn.id
        let server = conn.server
        Task { await fetchCapabilities(id: id, server: server, session: session) }
    }

    func cacheCapabilities(_ probe: ServerCapabilitiesDTO, for id: String, session: UUID) {
        guard probe.reachable, let conn = connections[id], conn.localSessionId == session else { return }
        capabilities[id] = probe
        applyCapabilities(probe, to: conn)
    }

    private func applyCapabilities(_ probe: ServerCapabilitiesDTO, to conn: WifiConnection) {
        conn.setMaxControllers(probe.maxControllers)
        conn.setHostAudio(probe.audioVerdict)
        conn.setHostMouseControl(probe.host.mouseControl.supported && probe.host.mouseControl.available)
        conn.setScreenCapabilities(
            hostScreenPresent: probe.host.screenPresent,
            hostScreenSupported: probe.host.screen.supported,
            hostScreenAvailable: probe.host.screen.available,
            hostSoundSupported: probe.host.sound.supported,
            hostSoundAvailable: probe.host.sound.available,
            hostPipeline: probe.host.pipelineCapabilities
        )
        if probe.host.screenPresent, !probe.host.screen.supported {
            store.markScreenRevoked(for: conn.id)
        }
        if let mac = normalizeMacAddress(probe.macAddress) {
            store.setMacAddress(mac, for: conn.id)
        }
        conn.setCapabilitiesBackendAvailable(probe.capabilitiesBackendAvailable)
    }

    // MARK: - Proactive re-key

    /// Re-PUT before the send counter can exhaust: the token, salt and key
    /// rotate and the counters restart on the same socket, so the hot path
    /// never blips. Failures stay silent; death and terminal-auth paths
    /// already report a satellite that is gone.
    func rekeySession(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let session = conn.localSessionId, let client = conn.client else { return }
        let id = conn.id
        let server = conn.server
        guard let pairingKey = await pairingKeyData(for: id), conn.localSessionId == session else { return }
        let slots = submittedSlots(on: conn)
        let resp = await putSession(
            server: server,
            pairingKey: pairingKey,
            controllers: slots.map(\.descriptor),
            protocolVersion: conn.offeredProtocolVersion,
            mouseControl: conn.wantsMouseControl,
            screen: conn.wantsScreen
        )
        guard conn.localSessionId == session else { return }
        if resp.unauthorized || resp.verdict == .unauthorized {
            handleTerminalAuth(id, loud: false)
            return
        }
        applyRekey(resp, sent: slots, conn: conn, client: client, server: server, pairingKey: pairingKey)
    }

    /// A death and reconnect during the PUT's flight replaced the session;
    /// stale material must not re-arm the dead client.
    private func applyRekey(
        _ resp: SessionResponse,
        sent: [SubmittedSlot],
        conn: WifiConnection,
        client: SatelliteClient,
        server: DiscoveredServer,
        pairingKey: Data
    ) {
        guard case let .granted(grant) = Self.classifyOpen(resp),
              grant.connectionId == conn.connectionId,
              let material = Self.sessionMaterial(tokenHex: grant.tokenHex, saltHex: grant.saltHex, pairingKey: pairingKey),
              let udpPort = UInt16(exactly: server.udpPort) else { return }
        let negotiated = settleAccepted(echoedVersion: resp.protocolVersion)
        client.setConnectionParams(
            host: server.ip,
            udpPort: udpPort,
            token: material.token,
            sessionKey: material.key,
            protocolVersion: negotiated.settledVersion
        )
        conn.adoptProtocol(negotiated)
        conn.setMaxControllers(resp.maxControllers)
        conn.setLastAppliedEpoch(resp.epoch)
        conn.setMouseControlGrant(resp.mouseControl)
        conn.setKeyboardControlGrant(resp.keyboardControl)
        conn.setClipboardGrant(resp.clipboard)
        applyScreenGrantPersistence(resp, conn: conn)
        recordRenewedSlots(resp.controllers, sent: sent, conn: conn)
    }
}

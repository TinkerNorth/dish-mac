// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Owns Satellite session `PUT /api/connections`, HKDF session-key handoff,
/// protocol version negotiation, catalog & capabilities caching, proactive re-key,
/// and per-slot REST convergence extracted from `WifiConnectionManager`.
@MainActor
final class SatelliteSessionCoordinator {

    var catalogs: [String: CatalogDTO] = [:]
    var capabilities: [String: ServerCapabilitiesDTO] = [:]
    let typeOverrides = ControllerTypeStore()
    let motionStatus = MotionBackendStatusStore()
    let applyAnswers = SlotApplyStore()
    weak var manager: WifiConnectionManager?

    nonisolated static func classifyOpen(_ resp: SessionResponse) -> SatelliteOpenOutcome {
        if resp.unauthorized || resp.verdict == .unauthorized {
            return .unauthorized
        }
        if resp.verdict == .versionMismatch {
            return .versionMismatch(supported: resp.supportedProtocol, supportedMin: resp.supportedProtocolMin)
        }
        guard resp.reachable,
              let connectionId = resp.connectionId,
              let tokenHex = resp.token,
              let saltHex = resp.sessionSalt else { return .refused }
        return .granted(SatelliteSessionGrant(connectionId: connectionId, tokenHex: tokenHex, saltHex: saltHex))
    }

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

    nonisolated static func versionFailure(for verdict: ProtocolVerdict) -> ConnectionFailure {
        switch verdict {
        case .updateDish: .dishUpdateRequired
        case .updateSatellite: .satelliteUpdateRequired
        case .unusable, .retryLower, .settled: .protocolMismatch
        }
    }

    // MARK: - Open & Re-key

    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        guard let manager else { return }
        let id = WifiConnection.idFor(server)
        guard conn.state == .linking, let session = conn.localSessionId else { return }
        let key = await manager.authAndDiag.pairingKeyData(for: id)
        guard conn.localSessionId == session else { return }
        guard let pairingKey = key else {
            conn.markDisconnected()
            if intent != .userInitiated {
                manager.markStale(id)
            }
            manager.emitFailureIfUserInitiated(intent, .noSharedKey)
            return
        }
        await readUnreadMetadata(id: id, server: server, session: session)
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
        await handleOpenResponse(
            resp, conn: conn, server: server, pairingKey: pairingKey, slots: slots, session: session, offered: offered, intent: intent
        )
    }

    private func readUnreadMetadata(id: String, server: DiscoveredServer, session: UUID) async {
        if catalogs[id] == nil {
            await fetchCatalog(id: id, server: server)
        }
        if capabilities[id] == nil {
            await fetchCapabilities(id: id, server: server, session: session)
        }
    }

    private func handleOpenResponse(
        _ resp: SessionResponse,
        conn: WifiConnection,
        server: DiscoveredServer,
        pairingKey: Data,
        slots: [SubmittedSlot],
        session: UUID,
        offered: Int,
        intent: ConnectIntent
    ) async {
        guard let manager else { return }
        let id = WifiConnection.idFor(server)
        switch Self.classifyOpen(resp) {
        case .unauthorized:
            manager.authAndDiag.handleTerminalAuth(id, loud: intent == .userInitiated)
        case let .versionMismatch(supported, supportedMin):
            if lowerOfferOrFail(conn, intent: intent, offered: offered, supported: supported, supportedMin: supportedMin) {
                await openSession(conn: conn, server: server, intent: intent)
            }
        case .refused:
            failRefusedOpen(conn, server: server, id: id, intent: intent, httpStatus: resp.httpStatus, detail: resp.error)
        case let .granted(grant):
            let opened = SatelliteOpenedSession(grant: grant, response: resp, sent: slots, session: session)
            await adoptGrant(opened, conn: conn, server: server, pairingKey: pairingKey, intent: intent)
        }
    }

    func rekeySession(_ conn: WifiConnection) async {
        guard let manager, conn.hasLiveSession, let session = conn.localSessionId, let client = conn.client else { return }
        let id = conn.id
        let server = conn.server
        guard let pairingKey = await manager.authAndDiag.pairingKeyData(for: id), conn.localSessionId == session else { return }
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
            manager.authAndDiag.handleTerminalAuth(id, loud: false)
            return
        }
        applyRekey(resp, sent: slots, conn: conn, client: client, server: server, pairingKey: pairingKey)
    }

    // MARK: - Version negotiation

    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> SatelliteOfferStep {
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
            manager?.emitFailureIfUserInitiated(intent, failure)
            return false
        }
    }

    // MARK: - Catalog & Capabilities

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

    func fetchCatalog(id: String, server: DiscoveredServer) async {
        guard let manager else { return }
        await cacheCatalog(manager.http.getCatalog(ip: server.ip, port: server.httpPort), for: id)
    }

    func cacheCatalog(_ catalog: CatalogDTO, for id: String) {
        guard !catalog.controllerTypes.isEmpty else { return }
        catalogs[id] = catalog
    }

    func defaultControllerType(for id: String, family: PadFamily = .other) -> Int {
        preferredControllerType(in: catalogs[id], for: family)
    }

    func resolveControllerType(for id: String, slotId: String, family: PadFamily) -> Int {
        emulatedControllerType(
            override: typeOverrides.typeFor(SlotKey(connectionId: id, slotId: slotId)),
            catalog: catalogs[id],
            family: family
        )
    }

    func refreshCapabilitiesForLiveSession(_ conn: WifiConnection) {
        guard conn.hasLiveSession, let session = conn.localSessionId else { return }
        let id = conn.id
        let server = conn.server
        Task { await fetchCapabilities(id: id, server: server, session: session) }
    }

    func cacheCapabilities(_ probe: ServerCapabilitiesDTO, for id: String, session: UUID) {
        guard let manager, probe.reachable, let conn = manager.connections[id], conn.localSessionId == session else { return }
        capabilities[id] = probe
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
            manager.store.markScreenRevoked(for: conn.id)
        }
        if let mac = normalizeMacAddress(probe.macAddress) {
            manager.store.setMacAddress(mac, for: conn.id)
        }
        conn.setCapabilitiesBackendAvailable(probe.capabilitiesBackendAvailable)
    }

    func clearConnection(_ id: String, dropOverrides: Bool) {
        catalogs.removeValue(forKey: id)
        capabilities.removeValue(forKey: id)
        if dropOverrides {
            typeOverrides.clearConnection(id)
            motionStatus.clearConnection(id)
            applyAnswers.clearConnection(id)
        }
    }
}

private extension SatelliteSessionCoordinator {

    // MARK: - Private helpers

    func fetchCapabilities(id: String, server: DiscoveredServer, session: UUID) async {
        guard let manager, manager.connections[id]?.localSessionId == session else { return }
        let probe = await manager.http.getCapabilities(ip: server.ip, port: server.httpPort)
        cacheCapabilities(probe, for: id, session: session)
    }

    func putSession(
        server: DiscoveredServer,
        pairingKey: Data,
        controllers: [ControllerDescriptor],
        protocolVersion: Int,
        mouseControl: Bool,
        screen: Bool
    ) async -> SessionResponse {
        guard let manager else { return SessionResponse(reachable: false) }
        let proof = SessionCrypto.hmacProofHex(pairingKey: pairingKey, deviceId: manager.deviceId)
        let speaksV7 = ProtocolConstants.settledSpeaksV7(protocolVersion)
        return await manager.http.putSession(
            ip: server.ip,
            port: server.httpPort,
            deviceId: manager.deviceId,
            deviceName: manager.deviceName,
            hmacProof: proof,
            controllers: controllers,
            protocolVersion: protocolVersion,
            mouseControl: mouseControl,
            keyboardControl: speaksV7,
            clipboard: speaksV7,
            screen: screen
        )
    }

    func failRefusedOpen(
        _ conn: WifiConnection,
        server: DiscoveredServer,
        id: String,
        intent: ConnectIntent,
        httpStatus: Int,
        detail: String?
    ) {
        guard let manager else { return }
        conn.markDisconnected()
        let identityChanged = manager.pinMismatches.consume(server.ip)
        conn.setIdentityChanged(identityChanged)
        conn.setPcBusy(httpStatus == 503)
        if identityChanged {
            manager.emitFailureIfUserInitiated(intent, .identityChanged)
        } else if intent == .userInitiated {
            manager.events.send(.failure(.sessionRefused(detail: detail)))
        } else {
            manager.reconnectScheduler.scheduleRetry(id)
        }
    }

    func adoptGrant(
        _ opened: SatelliteOpenedSession,
        conn: WifiConnection,
        server: DiscoveredServer,
        pairingKey: Data,
        intent: ConnectIntent
    ) async {
        guard let manager else { return }
        let id = conn.id
        let grant = opened.grant
        let response = opened.response
        guard let material = Self.sessionMaterial(tokenHex: grant.tokenHex, saltHex: grant.saltHex, pairingKey: pairingKey),
              let udpPort = UInt16(exactly: server.udpPort) else
        {
            conn.markDisconnected()
            manager.emitFailureIfUserInitiated(intent, .badSessionMaterial)
            return
        }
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
            failAimedClient(conn, id: id, intent: intent)
            return
        }
        applyGrantedState(opened, conn: conn, server: server, negotiated: negotiated)
        await fetchCatalog(id: id, server: server)
        await fetchCapabilities(id: id, server: server, session: opened.session)
        guard conn.localSessionId == opened.session else { return }
        conn.markConnected(
            client: client,
            connectionId: grant.connectionId,
            epoch: response.epoch,
            hooks: manager.reconnectScheduler.makeHooks(id: id)
        )
    }

    func failAimedClient(_ conn: WifiConnection, id: String, intent: ConnectIntent) {
        conn.markDisconnected()
        if intent == .userInitiated {
            manager?.events.send(.failure(.sessionLinkFailed))
        } else {
            manager?.reconnectScheduler.scheduleRetry(id)
        }
    }

    func applyGrantedState(
        _ opened: SatelliteOpenedSession,
        conn: WifiConnection,
        server: DiscoveredServer,
        negotiated: ProtocolOutcome
    ) {
        let response = opened.response
        conn.adoptProtocol(negotiated)
        conn.setMaxControllers(response.maxControllers)
        manager?.store.remember(server)
        manager?.clearStale(conn.id)
        manager?.reconnectScheduler.clearRetry(conn.id)
        recordSlotOutcomes(response, sent: opened.sent, conn: conn)
        conn.setMouseControlGrant(response.mouseControl)
        conn.setKeyboardControlGrant(response.keyboardControl)
        conn.setClipboardGrant(response.clipboard)
        applyScreenGrantPersistence(response, conn: conn)
    }

    func applyRekey(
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

    func applyScreenGrantPersistence(_ response: SessionResponse, conn: WifiConnection) {
        guard let manager else { return }
        conn.setScreenGrant(response.screen, present: response.screenPresent)
        if response.screenPresent {
            if response.screen.granted {
                manager.store.markScreenGranted(for: conn.id)
            } else {
                manager.store.markScreenRevoked(for: conn.id)
            }
        } else if conn.screenAccess.hostScreenPresent, !conn.screenAccess.hostScreenSupported {
            manager.store.markScreenRevoked(for: conn.id)
        }
    }
}

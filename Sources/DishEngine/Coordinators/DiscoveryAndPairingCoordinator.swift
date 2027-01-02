// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Layer-3 non-`@Observable` coordinator owning surface-gated LAN discovery,
/// Local Network priming & denial recovery, Satellite/Moonlight pairing & PIN overlays,
/// and per-connection connect/disconnect/forget intents.
@MainActor
package final class DiscoveryAndPairingCoordinator {

    private let runtime: EngineRuntime
    private let connectionsStore: ConnectionsStore

    var activeDiscoverySurfaces: Set<DiscoverySurface> = []
    private var localNetworkRecheckTask: Task<Void, Never>?

    var lifecycleFlagsProvider: () -> (visible: Bool, miniaturized: Bool, asleep: Bool, hidden: Bool) = {
        (false, false, false, false)
    }

    var onReportFailure: (ConnectionFailure) -> Void = { _ in }
    var onClearForgottenHost: (String) -> Void = { _ in }
    var onDismissCustomConnection: () -> Void = {}

    init(runtime: EngineRuntime, connectionsStore: ConnectionsStore) {
        self.runtime = runtime
        self.connectionsStore = connectionsStore
    }

    // MARK: - Discovery & Local Network

    var canRunForegroundDiscovery: Bool {
        let flags = lifecycleFlagsProvider()
        guard flags.visible,
              !flags.miniaturized,
              !flags.asleep,
              !flags.hidden,
              connectionsStore.facts.localNetworkPrimed,
              !runtime.wifi.localNetworkDenied,
              !runtime.moonlight.localNetworkDenied else
        {
            return false
        }

        let allowWhileStreaming = activeDiscoverySurfaces.contains(.connections)
            || activeDiscoverySurfaces.contains(.editBinding)
            || activeDiscoverySurfaces.contains(.setupDestination)
        return runtime.wakePipeline.streamingCount.state == 0 || allowWhileStreaming
    }

    package func syncForegroundDiscovery() {
        if canRunForegroundDiscovery {
            runtime.wifi.startContinuousDiscovery()
            runtime.moonlight.startContinuousDiscovery()
        } else {
            runtime.wifi.stopContinuousDiscovery()
            runtime.moonlight.stopContinuousDiscovery()
        }
    }

    package func setDiscoverySurface(_ surface: DiscoverySurface, active: Bool) {
        if active {
            activeDiscoverySurfaces.insert(surface)
        } else {
            activeDiscoverySurfaces.remove(surface)
        }
        syncForegroundDiscovery()
    }

    package func updateSetupDiscoverySurface(_ step: SetupStep?) {
        activeDiscoverySurfaces.remove(.setupInput)
        activeDiscoverySurfaces.remove(.setupDestination)
        if let step {
            activeDiscoverySurfaces.insert(step == .destination ? .setupDestination : .setupInput)
        }
        syncForegroundDiscovery()
    }

    package func primeLocalNetwork() {
        markLocalNetworkPrimed()
        runtime.wifi.autoReconnectAll()
        syncForegroundDiscovery()
        if !runtime.wifi.isScanning, !runtime.wifi.isDiscoveryActive {
            scanAsThePageOpens()
        }
    }

    func markLocalNetworkPrimed() {
        runtime.store.onboarding.markLocalNetworkPrimed()
        connectionsStore.facts.localNetworkPrimed = true
    }

    func scanIfPrimed() {
        guard connectionsStore.facts.localNetworkPrimed else { return }
        syncForegroundDiscovery()
    }

    package func startScan() {
        markLocalNetworkPrimed()
        runtime.wifi.startDiscovery()
        runtime.moonlight.startDiscovery()
        syncForegroundDiscovery()
    }

    @discardableResult
    package func scanIfPermitted() -> Bool {
        guard connectionsStore.canTriggerBackgroundScan else { return false }
        runtime.wifi.startDiscovery()
        runtime.moonlight.startDiscovery()
        syncForegroundDiscovery()
        return true
    }

    package func scanAsThePageOpens() {
        runtime.wifi.startDiscovery(trigger: .pageOpened)
        runtime.moonlight.startDiscovery()
    }

    func recheckLocalNetworkDenialRecovery() {
        guard connectionsStore.facts.localNetworkPrimed,
              runtime.wifi.localNetworkDenied || runtime.moonlight.localNetworkDenied else
        {
            return
        }

        let checkWifi = runtime.wifi.localNetworkDenied
        let checkMoonlight = runtime.moonlight.localNetworkDenied
        localNetworkRecheckTask?.cancel()
        localNetworkRecheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let wifiStillDenied = await runtime.wifi.discovery.checkDenied()
            guard !Task.isCancelled else { return }
            let moonOutcome: BonjourScan.Outcome<MoonlightHost>? = checkMoonlight && !wifiStillDenied
                ? await runtime.moonlight.discoverOutcome()
                : nil
            guard !Task.isCancelled else { return }
            applyLocalNetworkRecovery(
                checkWifi: checkWifi,
                checkMoonlight: checkMoonlight,
                wifiStillDenied: wifiStillDenied,
                moonOutcome: moonOutcome
            )
            localNetworkRecheckTask = nil
        }
    }

    private func applyLocalNetworkRecovery(
        checkWifi: Bool,
        checkMoonlight: Bool,
        wifiStillDenied: Bool,
        moonOutcome: BonjourScan.Outcome<MoonlightHost>?
    ) {
        var recovered = false
        if checkWifi, !wifiStillDenied {
            runtime.wifi.clearLocalNetworkDenied()
            runtime.wifi.autoReconnectAll()
            recovered = true
        }
        if checkMoonlight, !wifiStillDenied, let moonOutcome, !moonOutcome.localNetworkDenied {
            runtime.moonlight.setLocalNetworkDenied(false)
            runtime.moonlight.retrySessions()
            recovered = true
        }
        if recovered {
            syncForegroundDiscovery()
            if canRunForegroundDiscovery {
                runtime.wifi.startDiscovery(trigger: .wake)
                runtime.moonlight.startDiscovery()
            }
        }
    }

    func followPairing(_ attempts: [String: PairingAttempt]) {
        if connectionsStore.pairing.attempts != attempts {
            connectionsStore.pairing.attempts = attempts
        }
        if let target = connectionsStore.pairing.pairingTarget, attempts[target.id] == nil {
            connectionsStore.pairing.pairingTarget = nil
            connectionsStore.pairing.pairingOverlayVisible = true
        }
        refreshOpenPairing(attempts: attempts)
    }

    func handleMoonlightEvent(_ event: MoonlightConnectionEvent) {
        switch event {
        case let .pairingPinReady(host, pin):
            connectionsStore.pairing.moonlightPin = MoonlightPinPrompt(host: host, pin: pin)
            connectionsStore.pairing.moonlightPinOverlayVisible = true
        case let .paired(host), let .pairingFailed(host, _):
            if connectionsStore.pairing.moonlightPin?.host.id == host.id {
                connectionsStore.pairing.moonlightPin = nil
                connectionsStore.pairing.moonlightPinOverlayVisible = true
            }
        case .hostReplaced, .appAlreadyRunning, .rejoinRefused, .launchRefused, .setupFailed, .hostFull, .endedByHost,
             .appCloseRequested, .noHostAnswered, .noAppsAvailable, .appRemoved:
            break
        }
    }

    func reportPairingFailure(serverId: String, _ failure: ConnectionFailure) {
        if connectionsStore.pairing.pairingTarget?.id == serverId {
            return
        }
        onReportFailure(failure)
    }

    func refreshOpenPairing(attempts: [String: PairingAttempt]? = nil) {
        let map = attempts ?? runtime.wifi.pairingAttempts.state
        let next: OpenPairing? = if let server = connectionsStore.pairing.pairingTarget, let attempt = map[server.id] {
            OpenPairing(server: server, attempt: attempt)
        } else {
            nil
        }
        if connectionsStore.pairing.openPairing != next {
            connectionsStore.pairing.openPairing = next
        }
    }

    func pairableServer(_ id: String) -> DiscoveredServer? {
        let current = connectionsStore.pairing.pairingTarget?.id == id ? connectionsStore.pairing.pairingTarget : nil
        let pooled = runtime.wifi.get(id)?.server
        let discovered = runtime.wifi.discoveredServers.first { $0.id == id }
        let remembered = runtime.wifi.remembered().first { $0.id == id }?.toDiscovered()
        return pooled ?? discovered ?? remembered ?? current
    }

    private func closeCard(otherThan id: String) {
        if let open = connectionsStore.pairing.pairingTarget, open.id != id {
            cancelPairing(open.id)
        }
    }
}

package extension DiscoveryAndPairingCoordinator {

    func beginPairing(_ server: DiscoveredServer) {
        if connectionsStore.pairing.pairingTarget?.id == server.id,
           let existing = runtime.wifi.pairingAttempts.state[server.id],
           existing.phase == .awaiting
        {
            connectionsStore.pairing.pairingTarget = server
            connectionsStore.pairing.pairingOverlayVisible = true
            refreshOpenPairing()
            return
        }
        closeCard(otherThan: server.id)
        runtime.wifi.pairWithClientPin(server, clientPin: PairingClient.generateClientPin())
        connectionsStore.pairing.pairingTarget = server
        connectionsStore.pairing.pairingOverlayVisible = true
        refreshOpenPairing()
    }

    func beginPairing(serverId: String) {
        guard let server = pairableServer(serverId) else { return }
        beginPairing(server)
    }

    func submitPin(_ serverId: String, pin: String) {
        guard let server = pairableServer(serverId) else { return }
        runtime.wifi.pairWithPin(server, pin: pin)
    }

    func newCode(_ serverId: String) {
        let previousPin = runtime.wifi.pairingAttempts.state[serverId]?.clientPin
        guard let server = pairableServer(serverId) else { return }
        runtime.wifi.cancelApproval(serverId)
        var freshPin = PairingClient.generateClientPin()
        while freshPin == previousPin {
            freshPin = PairingClient.generateClientPin()
        }
        closeCard(otherThan: server.id)
        runtime.wifi.pairWithClientPin(server, clientPin: freshPin)
        connectionsStore.pairing.pairingTarget = server
        connectionsStore.pairing.pairingOverlayVisible = true
        refreshOpenPairing()
    }

    func cancelPairing(_ serverId: String) {
        runtime.wifi.cancelApproval(serverId)
        if connectionsStore.pairing.pairingTarget?.id == serverId {
            connectionsStore.pairing.pairingTarget = nil
            connectionsStore.pairing.pairingOverlayVisible = true
            refreshOpenPairing()
        }
    }

    func minimizePairingOverlay() {
        connectionsStore.pairing.pairingOverlayVisible = false
    }

    func showPairingOverlay() {
        if connectionsStore.pairing.pairingTarget != nil {
            connectionsStore.pairing.pairingOverlayVisible = true
        }
    }

    func minimizeMoonlightPinOverlay() {
        connectionsStore.pairing.moonlightPinOverlayVisible = false
    }

    func showMoonlightPinOverlay() {
        if connectionsStore.pairing.moonlightPin != nil {
            connectionsStore.pairing.moonlightPinOverlayVisible = true
        }
    }

    @discardableResult
    func handleWelcomeExitCommand() -> Bool {
        if connectionsStore.pairing.openPairing != nil, connectionsStore.pairing.pairingOverlayVisible {
            minimizePairingOverlay()
            return true
        }
        if connectionsStore.pairing.moonlightPin != nil, connectionsStore.pairing.moonlightPinOverlayVisible {
            minimizeMoonlightPinOverlay()
            return true
        }
        if connectionsStore.pairing.customConnectionSheet.isPresented {
            onDismissCustomConnection()
            return true
        }
        return false
    }

    func leftConnections() {
        if let open = connectionsStore.pairing.pairingTarget {
            cancelPairing(open.id)
        }
    }

    func pairMoonlight(_ hostId: String) {
        guard let host = runtime.moonlight.hostFor(hostId) else { return }
        runtime.moonlight.startPairing(host)
    }

    func cancelMoonlightPairing(_ hostId: String) {
        runtime.moonlight.cancelPairing(hostId: hostId)
        if connectionsStore.pairing.moonlightPin?.host.id == hostId {
            connectionsStore.pairing.moonlightPin = nil
            connectionsStore.pairing.moonlightPinOverlayVisible = true
        }
    }

    func cancelActiveMoonlightPin() {
        if let prompt = connectionsStore.pairing.moonlightPin {
            cancelMoonlightPairing(prompt.host.id)
        }
    }

    func newMoonlightCode(_ hostId: String) {
        cancelMoonlightPairing(hostId)
        pairMoonlight(hostId)
    }

    func quitMoonlightApp(_ hostId: String) {
        guard let host = runtime.moonlight.hostFor(hostId) else { return }
        runtime.moonlight.quitHostApp(host)
    }

    func pickMoonlightApp(_ hostId: String, appId: String) {
        let listed = runtime.moonlight.hostApps[hostId] ?? []
        let title = listed.first { $0.id == appId }?.title ?? ""
        runtime.moonlight.rememberApp(hostId: hostId, appId: appId, appName: title)
    }

    func pairConnection(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            pairMoonlight(id)
        } else {
            beginPairing(serverId: id)
        }
    }

    func cancelConnectionPairing(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            cancelMoonlightPairing(id)
        } else {
            cancelPairing(id)
        }
    }

    func disconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            runtime.moonlight.disconnect(hostId: id)
        } else {
            runtime.wifi.disconnect(id: id)
        }
    }

    func connect(_ server: DiscoveredServer) {
        runtime.wifi.connect(to: server)
    }

    @discardableResult
    func connectManual(_ text: String) -> Bool {
        guard let parsed = DiscoveredServer.manual(from: text) else { return false }
        let server = ManualAddressDeduplication.resolveSatelliteCandidate(
            host: parsed.name,
            resolvedIp: parsed.ip,
            controlPort: parsed.httpPort,
            udpPort: parsed.udpPort,
            remembered: runtime.store.remembered(),
            discovered: runtime.wifi.discoveredServers,
            pooled: runtime.wifi.connections.values.map(\.server)
        )
        runtime.wifi.connect(to: server)
        return true
    }

    @discardableResult
    func addMoonlightHost(_ text: String) -> Bool {
        guard let address = moonlightAddress(from: text) else { return false }
        runtime.moonlight.addManualHost(address)
        return true
    }

    @discardableResult
    func addByAddress(_ field: AddressField, _ text: String) -> Bool {
        let accepted = switch field {
        case .satellite: connectManual(text)
        case .moonlight: addMoonlightHost(text)
        }
        connectionsStore.facts.rejectedAddress = accepted ? nil : field
        return accepted
    }

    func clearAddressError() {
        connectionsStore.facts.rejectedAddress = nil
    }

    func reconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            runtime.moonlight.reconnectHost(id)
            return
        }
        guard let server = pairableServer(id) else { return }
        connect(server)
    }

    func perform(_ action: SatelliteRowAction, on id: String) {
        switch action {
        case .disconnect: disconnect(id)
        case .cancel:
            cancelPairing(id)
            disconnect(id)
        case .pair: beginPairing(serverId: id)
        case .connect: reconnect(id)
        }
    }

    func perform(_ action: MoonlightRowAction, onHost hostId: String) {
        switch action {
        case .pair, .rePair: pairMoonlight(hostId)
        case .disconnect: disconnect(hostId)
        case .reconnect, .startSession, .retry: runtime.moonlight.reconnectHost(hostId)
        case .quitApp: quitMoonlightApp(hostId)
        }
    }

    func requestForget(_ id: String) {
        connectionsStore.facts.pendingForget = id
    }

    func confirmForget() {
        guard let id = connectionsStore.facts.pendingForget else { return }
        connectionsStore.facts.pendingForget = nil
        forget(id)
    }

    func cancelForget() {
        connectionsStore.facts.pendingForget = nil
    }

    func forget(_ id: String) {
        runtime.hub.forgetBindings(of: id)
        runtime.store.forgetPerPcState(for: id)
        onClearForgottenHost(id)
        if ConnectionHub.isMoonlight(id) {
            runtime.moonlight.forget(hostId: id)
        } else {
            let stopDelta = runtime.screen.stopDeltaForForget(connectionId: id)
            runtime.wifi.forget(id: id, stopScreenDelta: stopDelta)
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// Value slice consolidating pairing overlay & custom connection sheet state.
package struct ConnectionPairingSlice: Equatable {
    package var attempts: [String: PairingAttempt] = [:]
    package var openPairing: OpenPairing?
    package var pairingTarget: DiscoveredServer?
    package var pairingOverlayVisible = true
    package var moonlightPin: MoonlightPinPrompt?
    package var moonlightPinOverlayVisible = true
    package var customConnectionSheet = CustomConnectionSheetState()

    package init() {}
}

/// Value slice consolidating Wake-on-LAN active, still-waiting (>= 15 s), and failed connection IDs.
package struct ConnectionWakeSlice: Equatable {
    package var wakingIds: Set<String> = []
    package var stillWaitingIds: Set<String> = []
    package var failedIds: Set<String> = []

    package init() {}
}

/// Typed per-connection actions dispatched by PC detail, card, and pairing views.
package enum ConnectionAction {
    case reconnect(String)
    case disconnect(String)
    case pair(String)
    case beginPairing(DiscoveredServer)
    case cancelPairing(String)
    case cancelConnectionPairing(String)
    case cancelMoonlightPairing(String)
    case submitPin(serverId: String, pin: String)
    case newCode(String)
    case newMoonlightCode(String)
    case showPairingOverlay
    case minimizePairingOverlay
    case showMoonlightPinOverlay
    case minimizeMoonlightPinOverlay
    case forget(String)
    case requestForget(String)
    case confirmForget
    case cancelForget
    case wake(String)
    case cancelWake(String)
    case cancelActive(String)
    case sleep(String)
    case pickMoonlightApp(hostId: String, appId: String)
    case performSatellite(SatelliteRowAction, connectionId: String)
    case performMoonlight(MoonlightRowAction, hostId: String)
    case setMacAddress(String?, connectionId: String)
    case setPreferredProtocol(HostProtocolKind?, connectionId: String)
    case setPcStreamOverride(StreamSettingsOverride, connectionId: String)
    case resetPcStreamOverride(connectionId: String)
    case setClipboardSync(Bool, connectionId: String)
    case setSwapCommandControl(Bool, connectionId: String)
}

/// Thin `@Observable` UI store for connections, discovery, 1 Hz host telemetry,
/// pairing overlays, Wake-on-LAN, and the Setup wizard (`9 <= 12` flat stored properties).
@MainActor
@Observable
package final class ConnectionsStore {

    package internal(set) var connections: [ConnectionSummary] = []
    package internal(set) var discoveredConnections: [ConnectionSummary] = []
    package internal(set) var hostTelemetry: [String: HostLiveTelemetry] = [:]
    package internal(set) var facts = ConnectionsFacts()
    package internal(set) var pairing = ConnectionPairingSlice()
    package internal(set) var wake = ConnectionWakeSlice()
    package internal(set) var setupPageFacts = SetupPageFacts()
    package internal(set) var streamOverridesRevision = 0

    @ObservationIgnored weak var container: AppContainer?

    package init() {}

    package var isScanning: Bool {
        facts.scanning || facts.moonlight.scanning
    }

    package var canScanLocalNetwork: Bool {
        facts.localNetworkPrimed && !facts.localNetworkDenied
    }

    package var canTriggerBackgroundScan: Bool {
        canScanLocalNetwork && !isScanning
    }

    package var hasLiveStream: Bool {
        container?.hasLiveStream ?? false
    }
}

package extension ConnectionsStore {

    func perform(_ action: ConnectionAction) {
        container?.performConnectionAction(action)
    }

    func reconnect(_ id: String) {
        perform(.reconnect(id))
    }

    func disconnect(_ id: String) {
        perform(.disconnect(id))
    }

    func pairConnection(_ id: String) {
        perform(.pair(id))
    }

    func beginPairing(_ server: DiscoveredServer) {
        perform(.beginPairing(server))
    }

    func beginPairing(serverId: String) {
        container?.coordinators.discovery.beginPairing(serverId: serverId)
    }

    func cancelConnectionPairing(_ id: String) {
        perform(.cancelConnectionPairing(id))
    }

    func cancelPairing(_ id: String) {
        perform(.cancelPairing(id))
    }

    func cancelMoonlightPairing(_ id: String) {
        perform(.cancelMoonlightPairing(id))
    }

    func submitPin(_ serverId: String, pin: String) {
        perform(.submitPin(serverId: serverId, pin: pin))
    }

    func newCode(_ serverId: String) {
        perform(.newCode(serverId))
    }

    func newMoonlightCode(_ hostId: String) {
        perform(.newMoonlightCode(hostId))
    }

    func requestForget(_ id: String) {
        perform(.requestForget(id))
    }

    func confirmForget() {
        perform(.confirmForget)
    }

    func cancelForget() {
        perform(.cancelForget)
    }

    func wakePc(connectionId: String) {
        perform(.wake(connectionId))
    }

    func cancelWake(connectionId: String) {
        perform(.cancelWake(connectionId))
    }

    func cancelActive(_ id: String) {
        perform(.cancelActive(id))
    }

    @discardableResult
    func setPreferredProtocol(_ proto: HostProtocolKind?, for connectionId: String) -> String {
        container?.coordinators.wakeOnLan.setPreferredProtocol(proto, for: connectionId) ?? connectionId
    }

    func pickMoonlightApp(_ hostId: String, appId: String) {
        perform(.pickMoonlightApp(hostId: hostId, appId: appId))
    }

    func performMoonlight(_ action: MoonlightRowAction, onHost hostId: String) {
        perform(.performMoonlight(action, hostId: hostId))
    }

    func scanAll() {
        container?.coordinators.discovery.startScan()
    }

    @discardableResult
    func scanIfPermitted() -> Bool {
        container?.coordinators.discovery.scanIfPermitted() ?? false
    }

    func primeLocalNetwork() {
        container?.coordinators.discovery.primeLocalNetwork()
    }

    func openCustomConnection(
        proto: CustomConnectionProtocol = .auto,
        initialAddress: String = "",
        initialUdpPort: String = ""
    ) {
        container?.coordinators.customConnection.openCustomConnection(
            proto: proto,
            initialAddress: initialAddress,
            initialUdpPort: initialUdpPort
        )
    }

    func dismissCustomConnection() {
        container?.coordinators.customConnection.dismissCustomConnection()
    }

    func connectCustomConnection(_ request: CustomConnectionRequest) async -> CustomConnectionOutcome {
        await container?.coordinators.customConnection.connectCustomConnection(request) ?? .cancelled
    }

    func editConnectionAddress(connectionId: String, request: CustomConnectionRequest) async -> EditAddressResult {
        await container?.coordinators.customConnection.editConnectionAddress(connectionId: connectionId, request: request)
            ?? EditAddressResult(outcome: .cancelled)
    }

    @discardableResult
    func handleWelcomeExitCommand() -> Bool {
        container?.coordinators.discovery.handleWelcomeExitCommand() ?? false
    }

    func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate {
        container?.coordinators.streamSettings.hostCapabilityGate(for: connectionId) ?? .unrestricted
    }

    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        _ = streamOverridesRevision
        return container?.coordinators.streamSettings.pcStreamOverride(for: connectionId) ?? StreamSettingsOverride()
    }

    func clipboardSyncEnabled(for connectionId: String) -> Bool {
        container?.coordinators.streamSettings.clipboardSyncEnabled(for: connectionId) ?? false
    }

    func swapCommandControl(for connectionId: String) -> Bool {
        container?.coordinators.streamSettings.swapCommandControl(for: connectionId) ?? false
    }

    func pickSetupPad(_ slotId: String) {
        container?.coordinators.setup.pickSetupPad(slotId)
    }

    func pickSetupDestination(_ connectionId: String) {
        container?.coordinators.setup.pickSetupDestination(connectionId)
    }

    func editSetup(_ event: BindingDraftEvent) {
        container?.coordinators.setup.editSetup(event)
    }

    func setupNext() {
        container?.coordinators.setup.setupNext()
    }

    func setupBack() {
        container?.coordinators.setup.setupBack()
    }

    func startSetupOver() {
        container?.coordinators.setup.startSetupOver()
    }

    @discardableResult
    func trySetupStepBack() -> Bool {
        container?.coordinators.setup.trySetupStepBack() ?? false
    }

    func stopAllStreaming() {
        container?.stopAllStreaming()
    }
}

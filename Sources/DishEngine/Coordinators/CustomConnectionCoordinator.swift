// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning unified Custom Connection probing
/// (Satellite + Moonlight LAN/WAN parallel race via `MainActorTicker`) and Edit Address
/// migration without mutating stored hosts on probe failure (D-83, D-98).
@MainActor
package final class CustomConnectionCoordinator {

    private let runtime: EngineRuntime
    private let connectionsStore: ConnectionsStore
    private let discovery: DiscoveryAndPairingCoordinator

    var customConnectionTask: Task<CustomConnectionOutcome, Never>?
    private var editAddressTask: Task<EditAddressResult, Never>?
    private var attemptId: UUID?
    var onMigrateHost: (String, String) -> Void = { _, _ in }

    init(
        runtime: EngineRuntime,
        connectionsStore: ConnectionsStore,
        discovery: DiscoveryAndPairingCoordinator
    ) {
        self.runtime = runtime
        self.connectionsStore = connectionsStore
        self.discovery = discovery
    }

    package func openCustomConnection(
        proto: CustomConnectionProtocol = .auto,
        initialAddress: String = "",
        initialUdpPort: String = ""
    ) {
        let nextGeneration = connectionsStore.pairing.customConnectionSheet.generation + 1
        cancelCustomConnection()
        connectionsStore.pairing.customConnectionSheet = CustomConnectionSheetState(
            isPresented: true,
            proto: proto,
            isSubmitting: false,
            initialAddress: initialAddress,
            initialUdpPort: initialUdpPort,
            generation: nextGeneration
        )
    }

    package func dismissCustomConnection() {
        cancelCustomConnection()
        connectionsStore.pairing.customConnectionSheet.isPresented = false
    }

    package func cancelCustomConnection() {
        attemptId = nil
        customConnectionTask?.cancel()
        customConnectionTask = nil
        editAddressTask?.cancel()
        editAddressTask = nil
        connectionsStore.pairing.customConnectionSheet.isSubmitting = false
        if let cancelledHostId = runtime.moonlight.cancelCustomPairing(),
           connectionsStore.pairing.moonlightPin?.host.id == cancelledHostId
        {
            connectionsStore.pairing.moonlightPin = nil
        }
    }

    package func connectCustomConnection(_ request: CustomConnectionRequest) async -> CustomConnectionOutcome {
        guard let validated = validateRequest(request) else {
            return validationFailure(for: request)
        }
        cancelCustomConnection()
        let currentAttemptId = UUID()
        attemptId = currentAttemptId
        connectionsStore.pairing.customConnectionSheet.isSubmitting = true
        let task = Task { @MainActor [weak self] () -> CustomConnectionOutcome in
            guard let self else { return .cancelled }
            let outcome = await runCustomProbe(
                request.proto,
                parsed: validated.parsed,
                udpPort: validated.udpPort,
                attemptId: currentAttemptId
            )
            clearAttempt(currentAttemptId)
            return outcome
        }
        customConnectionTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in self?.clearAttempt(currentAttemptId) }
        }
    }

    package func editConnectionAddress(
        connectionId: String,
        request: CustomConnectionRequest
    ) async -> EditAddressResult {
        guard let validated = validateRequest(request) else {
            return EditAddressResult(outcome: validationFailure(for: request))
        }
        cancelCustomConnection()
        let currentAttemptId = UUID()
        attemptId = currentAttemptId
        let task = Task { @MainActor [weak self] () -> EditAddressResult in
            guard let self else { return EditAddressResult(outcome: .cancelled) }
            let result = await runEditAddressProbe(
                connectionId: connectionId,
                proto: request.proto,
                parsed: validated.parsed,
                udpPort: validated.udpPort,
                attemptId: currentAttemptId
            )
            clearAttempt(currentAttemptId)
            return result
        }
        editAddressTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in self?.clearAttempt(currentAttemptId) }
        }
    }
}

private extension CustomConnectionCoordinator {

    func closeAfterSuccess() {
        attemptId = nil
        customConnectionTask = nil
        editAddressTask = nil
        connectionsStore.pairing.customConnectionSheet.isSubmitting = false
        connectionsStore.pairing.customConnectionSheet.isPresented = false
    }

    func clearAttempt(_ id: UUID) {
        guard attemptId == id else { return }
        attemptId = nil
        customConnectionTask = nil
        editAddressTask = nil
        connectionsStore.pairing.customConnectionSheet.isSubmitting = false
    }

    func validateRequest(_ request: CustomConnectionRequest) -> (parsed: ParsedCustomAddress, udpPort: Int)? {
        guard case let .success(parsed) = CustomConnectionAddressParser.parse(request.rawAddress) else {
            return nil
        }
        switch request.proto {
        case .satellite:
            guard !parsed.isIpv6, let udpPort = CustomConnectionAddressParser.parseUdpPort(request.rawUdpPort) else {
                return nil
            }
            return (parsed, udpPort)
        case .auto:
            guard let udpPort = CustomConnectionAddressParser.parseUdpPort(request.rawUdpPort) else {
                return nil
            }
            return (parsed, udpPort)
        case .moonlight, .punktfunk:
            return (parsed, CustomConnectionAddressParser.defaultSatelliteUdpPort)
        }
    }

    func validationFailure(for request: CustomConnectionRequest) -> CustomConnectionOutcome {
        switch CustomConnectionAddressParser.parse(request.rawAddress) {
        case let .failure(error):
            return .validationFailed(error)
        case let .success(parsed):
            if request.proto == .satellite, parsed.isIpv6 {
                return .validationFailed(.ipv6Unsupported)
            }
            return .invalidUdpPort
        }
    }

    func runEditAddressProbe(
        connectionId: String,
        proto: CustomConnectionProtocol,
        parsed: ParsedCustomAddress,
        udpPort: Int,
        attemptId: UUID
    ) async -> EditAddressResult {
        switch proto {
        case .satellite:
            let controlPort = parsed.port ?? CustomConnectionAddressParser.defaultSatelliteControlPort
            let result = await runtime.wifi.editRememberedAddress(
                connectionId: connectionId,
                host: parsed.host,
                controlPort: controlPort,
                udpPort: udpPort,
                isIpv6: parsed.isIpv6
            )
            guard !Task.isCancelled, self.attemptId == attemptId else { return EditAddressResult(outcome: .cancelled) }
            if let migratedId = result.migratedId, migratedId != connectionId {
                applySatelliteMigration(from: connectionId, to: migratedId)
            }
            runtime.hub.rebuild()
            return EditAddressResult(
                outcome: handleSatelliteOutcome(result.outcome, host: parsed.host),
                migratedConnectionId: result.migratedId
            )
        case .moonlight, .punktfunk, .auto:
            let port = UInt16(parsed.port ?? CustomConnectionAddressParser.defaultMoonlightPort)
            let result = await runtime.moonlight.editRememberedAddress(hostId: connectionId, address: parsed.host, httpPort: port)
            guard !Task.isCancelled, self.attemptId == attemptId else { return EditAddressResult(outcome: .cancelled) }
            if let migratedId = result.migratedId, migratedId != connectionId {
                applyMoonlightMigration(from: connectionId, to: migratedId)
            }
            runtime.hub.rebuild()
            return EditAddressResult(
                outcome: handleMoonlightOutcome(result.outcome, host: parsed.host),
                migratedConnectionId: result.migratedId
            )
        }
    }

    func applySatelliteMigration(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        runtime.store.migratePerPcState(from: oldId, to: newId)
        finishHostMigration(from: oldId, to: newId)
    }

    func applyMoonlightMigration(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        runtime.store.migrateMoonlightPerPcState(from: oldId, to: newId)
        finishHostMigration(from: oldId, to: newId)
    }

    func finishHostMigration(from oldId: String, to newId: String) {
        let slotMetadata = Dictionary(
            uniqueKeysWithValues: runtime.input.currentSlots.map { ($0.id, ($0.capabilities, $0.family)) }
        )
        runtime.hub.updateBindingTarget(from: oldId, to: newId, slotMetadata: slotMetadata)
        onMigrateHost(oldId, newId)
    }

    func runCustomProbe(
        _ proto: CustomConnectionProtocol,
        parsed: ParsedCustomAddress,
        udpPort: Int,
        attemptId: UUID
    ) async -> CustomConnectionOutcome {
        switch proto {
        case .auto:
            return await runAutoProbe(parsed: parsed, udpPort: udpPort, attemptId: attemptId)
        case .satellite:
            let controlPort = parsed.port ?? CustomConnectionAddressParser.defaultSatelliteControlPort
            let outcome = await runtime.wifi.probeAndConnectCustom(
                host: parsed.host,
                controlPort: controlPort,
                udpPort: udpPort,
                isIpv6: parsed.isIpv6
            )
            guard !Task.isCancelled, self.attemptId == attemptId else { return .cancelled }
            return handleSatelliteOutcome(outcome, host: parsed.host)
        case .moonlight, .punktfunk:
            let port = UInt16(parsed.port ?? CustomConnectionAddressParser.defaultMoonlightPort)
            let outcome = await runtime.moonlight.probeAndConnectCustom(address: parsed.host, httpPort: port)
            guard !Task.isCancelled, self.attemptId == attemptId else { return .cancelled }
            return handleMoonlightOutcome(outcome, host: parsed.host)
        }
    }

    func runAutoProbe(
        parsed: ParsedCustomAddress,
        udpPort: Int,
        attemptId: UUID
    ) async -> CustomConnectionOutcome {
        if let port = parsed.port, let single = CustomConnectionAutoProbePolicy.singleProtocolForExplicitPort(port) {
            let mapped: CustomConnectionProtocol = single == .satellite ? .satellite : .moonlight
            return await runCustomProbe(mapped, parsed: parsed, udpPort: udpPort, attemptId: attemptId)
        }
        let satPort = parsed.port ?? CustomConnectionAddressParser.defaultSatelliteControlPort
        let moonPort = UInt16(parsed.port ?? CustomConnectionAddressParser.defaultMoonlightPort)
        let deadlineSec = Double(CustomConnectionAutoProbePolicy.timeoutNs(for: parsed.host)) / 1_000_000_000.0
        let winner = await probeProtocolsInParallel(
            parsed: parsed,
            satPort: satPort,
            udpPort: udpPort,
            moonPort: moonPort,
            deadlineSeconds: deadlineSec
        )
        guard !Task.isCancelled, self.attemptId == attemptId else { return .cancelled }
        switch winner {
        case let .satellite(host, controlPort, udp):
            let outcome = await runtime.wifi.probeAndConnectCustom(
                host: host,
                controlPort: controlPort,
                udpPort: udp,
                isIpv6: parsed.isIpv6
            )
            guard !Task.isCancelled, self.attemptId == attemptId else { return .cancelled }
            return handleSatelliteOutcome(outcome, host: host)
        case let .moonlight(host, httpPort, _):
            let outcome = await runtime.moonlight.probeAndConnectCustom(address: host, httpPort: httpPort)
            guard !Task.isCancelled, self.attemptId == attemptId else { return .cancelled }
            return handleMoonlightOutcome(outcome, host: host)
        case nil:
            return .unreachable(host: parsed.host, proto: .auto, detail: parsed.host)
        }
    }

    func probeProtocolsInParallel(
        parsed: ParsedCustomAddress,
        satPort: Int,
        udpPort: Int,
        moonPort: UInt16,
        deadlineSeconds: TimeInterval
    ) async -> AutoProbeMatch? {
        let satTask: Task<AutoProbeMatch?, Never> = Task { @MainActor [weak self] in
            guard let self, !parsed.isIpv6 else { return nil }
            let ok = await runtime.wifi.isSatelliteReachable(host: parsed.host, controlPort: satPort)
            return ok ? .satellite(host: parsed.host, controlPort: satPort, udpPort: udpPort) : nil
        }
        let moonTask: Task<AutoProbeMatch?, Never> = Task { @MainActor [weak self] in
            guard let self else { return nil }
            let endpoint = MoonlightEndpoint(address: parsed.host, httpPort: moonPort)
            guard let info = await runtime.moonlight.plainServerInfo(endpoint) else { return nil }
            return .moonlight(host: parsed.host, httpPort: info.externalPort ?? moonPort, vendor: info.vendor)
        }
        let timeoutHandle = runtime.ticker.scheduleOnce(after: deadlineSeconds) {
            satTask.cancel()
            moonTask.cancel()
        }
        let satMatch = await satTask.value
        let moonMatch = await moonTask.value
        timeoutHandle.cancel()
        return CustomConnectionAutoProbePolicy.chooseWinner(from: [satMatch, moonMatch].compactMap(\.self))
    }

    func handleSatelliteOutcome(
        _ outcome: WifiConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            closeAfterSuccess()
            return .connectedOrUpdated
        case let .needsPairing(server):
            closeAfterSuccess()
            discovery.beginPairing(server)
            return .openedPairing
        case .ipv6Unsupported:
            return .validationFailed(.ipv6Unsupported)
        case let .unreachable(detail):
            return .unreachable(host: host, proto: .satellite, detail: detail)
        case .cancelled:
            return .cancelled
        }
    }

    func handleMoonlightOutcome(
        _ outcome: MoonlightConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            closeAfterSuccess()
            return .connectedOrUpdated
        case let .migrated(oldId, newId):
            applyMoonlightMigration(from: oldId, to: newId)
            runtime.hub.rebuild()
            closeAfterSuccess()
            return .connectedOrUpdated
        case .pairingStarted:
            closeAfterSuccess()
            return .openedPairing
        case let .unreachable(address):
            return .unreachable(host: address, proto: .moonlight, detail: address)
        case .cancelled:
            return .cancelled
        }
    }
}

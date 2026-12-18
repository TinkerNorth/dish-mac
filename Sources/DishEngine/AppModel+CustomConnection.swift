// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Submission payload for the unified Satellite + Moonlight Custom connection UI.
package struct CustomConnectionRequest: Equatable, Sendable {
    package let proto: CustomConnectionProtocol
    package let rawAddress: String
    package let rawUdpPort: String

    package init(proto: CustomConnectionProtocol, rawAddress: String, rawUdpPort: String = "") {
        self.proto = proto
        self.rawAddress = rawAddress
        self.rawUdpPort = rawUdpPort
    }
}

/// Synchronous validation & async probe result for Custom connection submission.
package enum CustomConnectionOutcome: Equatable, Sendable {
    case connectedOrUpdated
    case openedPairing
    case cancelled
    case validationFailed(CustomAddressError)
    case invalidUdpPort
    case unreachable(host: String, proto: CustomConnectionProtocol, detail: String)
}

/// Overlay / modal state tracked by `AppModel` so `Home` empty states, empty
/// `Destination` cards, and `File > Custom Connection` open one unified dialog
/// without SwiftUI `.sheet(` (D-83).
package struct CustomConnectionSheetState: Equatable, Sendable {
    package var isPresented = false
    package var proto: CustomConnectionProtocol = .satellite
    package var isSubmitting = false
    package var initialAddress = ""
    package var initialUdpPort = ""
    package var generation = 0

    package init(
        isPresented: Bool = false,
        proto: CustomConnectionProtocol = .satellite,
        isSubmitting: Bool = false,
        initialAddress: String = "",
        initialUdpPort: String = "",
        generation: Int = 0
    ) {
        self.isPresented = isPresented
        self.proto = proto
        self.isSubmitting = isSubmitting
        self.initialAddress = initialAddress
        self.initialUdpPort = initialUdpPort
        self.generation = generation
    }
}

package extension AppModel {

    func openCustomConnection(
        proto: CustomConnectionProtocol = .satellite,
        initialAddress: String = "",
        initialUdpPort: String = ""
    ) {
        let nextGeneration = customConnectionSheet.generation + 1
        cancelCustomConnection()
        customConnectionSheet = CustomConnectionSheetState(
            isPresented: true,
            proto: proto,
            isSubmitting: false,
            initialAddress: initialAddress,
            initialUdpPort: initialUdpPort,
            generation: nextGeneration
        )
    }

    func dismissCustomConnection() {
        cancelCustomConnection()
        customConnectionSheet.isPresented = false
    }

    /// Cancels any in-flight custom connection probe and any custom Moonlight pairing
    /// task immediately so a late answer can never mutate connection state, navigate,
    /// or open pairing.
    func cancelCustomConnection() {
        customConnectionAttemptId = nil
        customConnectionTask?.cancel()
        customConnectionTask = nil
        customConnectionSheet.isSubmitting = false
        if let cancelledHostId = moonlight.cancelCustomPairing(), moonlightPin?.host.id == cancelledHostId {
            moonlightPin = nil
        }
    }

    private func closeCustomConnectionAfterSuccess() {
        customConnectionAttemptId = nil
        customConnectionTask = nil
        customConnectionSheet.isSubmitting = false
        customConnectionSheet.isPresented = false
    }

    /// Validates input synchronously and probes the host over HTTP/TLS, transitioning
    /// directly to pairing when unpaired, updating stored hosts when paired, or
    /// returning a specific error while leaving the typed address intact.
    func connectCustomConnection(_ request: CustomConnectionRequest) async -> CustomConnectionOutcome {
        let parsed: ParsedCustomAddress
        switch CustomConnectionAddressParser.parse(request.rawAddress) {
        case let .success(addr):
            parsed = addr
        case let .failure(error):
            return .validationFailed(error)
        }
        let udpPort: Int
        switch request.proto {
        case .satellite:
            if parsed.isIpv6 {
                return .validationFailed(.ipv6Unsupported)
            }
            guard let parsedUdpPort = CustomConnectionAddressParser.parseUdpPort(request.rawUdpPort) else {
                return .invalidUdpPort
            }
            udpPort = parsedUdpPort
        case .moonlight:
            udpPort = CustomConnectionAddressParser.defaultSatelliteUdpPort
        }
        cancelCustomConnection()
        let attemptId = UUID()
        customConnectionAttemptId = attemptId
        customConnectionSheet.isSubmitting = true
        let task = Task { @MainActor [weak self] () -> CustomConnectionOutcome in
            guard let self else { return .cancelled }
            let outcome = await runCustomConnectionProbe(request.proto, parsed: parsed, udpPort: udpPort, attemptId: attemptId)
            clearCustomConnectionAttempt(attemptId)
            return outcome
        }
        customConnectionTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in
                self?.clearCustomConnectionAttempt(attemptId)
            }
        }
    }

    private func runCustomConnectionProbe(
        _ proto: CustomConnectionProtocol,
        parsed: ParsedCustomAddress,
        udpPort: Int,
        attemptId: UUID
    ) async -> CustomConnectionOutcome {
        switch proto {
        case .satellite:
            let controlPort = parsed.port ?? CustomConnectionAddressParser.defaultSatelliteControlPort
            let outcome = await wifi.probeAndConnectCustom(
                host: parsed.host,
                controlPort: controlPort,
                udpPort: udpPort,
                isIpv6: parsed.isIpv6
            )
            guard !Task.isCancelled, customConnectionAttemptId == attemptId else {
                return .cancelled
            }
            return handleSatelliteCustomOutcome(outcome, host: parsed.host)
        case .moonlight:
            let port = UInt16(parsed.port ?? CustomConnectionAddressParser.defaultMoonlightPort)
            let outcome = await moonlight.probeAndConnectCustom(address: parsed.host, httpPort: port)
            guard !Task.isCancelled, customConnectionAttemptId == attemptId else {
                return .cancelled
            }
            return handleMoonlightCustomOutcome(outcome, host: parsed.host)
        }
    }

    private func clearCustomConnectionAttempt(_ attemptId: UUID) {
        guard customConnectionAttemptId == attemptId else { return }
        customConnectionAttemptId = nil
        customConnectionTask = nil
        customConnectionSheet.isSubmitting = false
    }

    private func handleSatelliteCustomOutcome(
        _ outcome: WifiConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            closeCustomConnectionAfterSuccess()
            return .connectedOrUpdated
        case let .needsPairing(server):
            closeCustomConnectionAfterSuccess()
            beginPairing(server)
            return .openedPairing
        case .ipv6Unsupported:
            return .validationFailed(.ipv6Unsupported)
        case let .unreachable(detail):
            return .unreachable(host: host, proto: .satellite, detail: detail)
        case .cancelled:
            return .cancelled
        }
    }

    private func handleMoonlightCustomOutcome(
        _ outcome: MoonlightConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            closeCustomConnectionAfterSuccess()
            return .connectedOrUpdated
        case .pairingStarted:
            closeCustomConnectionAfterSuccess()
            return .openedPairing
        case let .unreachable(address):
            return .unreachable(host: address, proto: .moonlight, detail: address)
        case .cancelled:
            return .cancelled
        }
    }
}

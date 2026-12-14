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

    package init(isPresented: Bool = false, proto: CustomConnectionProtocol = .satellite) {
        self.isPresented = isPresented
        self.proto = proto
    }
}

package extension AppModel {

    func openCustomConnection(proto: CustomConnectionProtocol = .satellite) {
        customConnectionSheet = CustomConnectionSheetState(isPresented: true, proto: proto)
    }

    func dismissCustomConnection() {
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
        switch request.proto {
        case .satellite:
            if parsed.isIpv6 {
                return .validationFailed(.ipv6Unsupported)
            }
            guard let udpPort = CustomConnectionAddressParser.parseUdpPort(request.rawUdpPort) else {
                return .invalidUdpPort
            }
            let controlPort = parsed.port ?? CustomConnectionAddressParser.defaultSatelliteControlPort
            let outcome = await wifi.probeAndConnectCustom(
                host: parsed.host,
                controlPort: controlPort,
                udpPort: udpPort,
                isIpv6: parsed.isIpv6
            )
            return handleSatelliteCustomOutcome(outcome, host: parsed.host)
        case .moonlight:
            let port = UInt16(parsed.port ?? CustomConnectionAddressParser.defaultMoonlightPort)
            let outcome = await moonlight.probeAndConnectCustom(address: parsed.host, httpPort: port)
            return handleMoonlightCustomOutcome(outcome, host: parsed.host)
        }
    }

    private func handleSatelliteCustomOutcome(
        _ outcome: WifiConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            dismissCustomConnection()
            return .connectedOrUpdated
        case let .needsPairing(server):
            dismissCustomConnection()
            beginPairing(server)
            return .openedPairing
        case .ipv6Unsupported:
            return .validationFailed(.ipv6Unsupported)
        case let .unreachable(detail):
            return .unreachable(host: host, proto: .satellite, detail: detail)
        }
    }

    private func handleMoonlightCustomOutcome(
        _ outcome: MoonlightConnectionManager.CustomProbeOutcome,
        host: String
    ) -> CustomConnectionOutcome {
        switch outcome {
        case .connectedOrUpdated:
            dismissCustomConnection()
            return .connectedOrUpdated
        case .pairingStarted:
            dismissCustomConnection()
            return .openedPairing
        case let .unreachable(address):
            return .unreachable(host: address, proto: .moonlight, detail: address)
        }
    }
}

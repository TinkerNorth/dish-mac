// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

func customConnectionFormVisual(
    proto: CustomConnectionProtocol,
    draftAddress: String,
    isSubmitting: Bool,
    words: L10n = .app
) -> CustomConnectionFormVisual {
    let trimmed = draftAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    return CustomConnectionFormVisual(
        title: words.customConnection,
        protocolLabel: words.protocolLabel,
        satelliteLabel: words.satellite,
        moonlightLabel: words.moonlightHost,
        addressLabel: words.address,
        addressPlaceholder: words.hostOrIpPlaceholder,
        defaultPortHint: words.customConnectionDefaultPortHint,
        advancedTitle: words.advancedSection,
        udpPortLabel: words.udpPortLabel,
        udpPortPlaceholder: words.defaultUdpPortPlaceholder,
        connectLabel: isSubmitting ? words.connecting : words.connect,
        cancelLabel: words.cancel,
        canSubmit: !trimmed.isEmpty && !isSubmitting,
        canCancel: true,
        showsUdpSection: proto == .satellite,
        isSubmitting: isSubmitting
    )
}

func customConnectionKitVisual(
    isMoonlight: Bool,
    draftAddress: String,
    isSubmitting: Bool,
    words: L10n = .app
) -> CustomConnectionFormVisual {
    customConnectionFormVisual(
        proto: isMoonlight ? .moonlight : .satellite,
        draftAddress: draftAddress,
        isSubmitting: isSubmitting,
        words: words
    )
}

func editAddressKitVisual(
    isMoonlight: Bool,
    draftAddress: String,
    isSubmitting: Bool,
    words: L10n = .app
) -> CustomConnectionFormVisual {
    let trimmed = draftAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    return CustomConnectionFormVisual(
        title: words.editAddress,
        protocolLabel: words.protocolLabel,
        satelliteLabel: words.satellite,
        moonlightLabel: words.moonlightHost,
        addressLabel: words.address,
        addressPlaceholder: words.hostOrIpPlaceholder,
        defaultPortHint: words.customConnectionDefaultPortHint,
        advancedTitle: words.advancedSection,
        udpPortLabel: words.udpPortLabel,
        udpPortPlaceholder: words.defaultUdpPortPlaceholder,
        connectLabel: isSubmitting ? words.connecting : words.saveAddress,
        cancelLabel: words.cancel,
        canSubmit: !trimmed.isEmpty && !isSubmitting,
        canCancel: true,
        showsUdpSection: !isMoonlight,
        isSubmitting: isSubmitting,
        protocolLocked: true
    )
}

@MainActor
func submitEditAddressForm(
    _ model: AppModel,
    connectionId: String,
    isMoonlight: Bool,
    address: String,
    udpPort: String,
    words: L10n = .app,
    onMigrated: (@MainActor (String) -> Void)? = nil
) async -> CustomConnectionSubmitResult {
    let req = CustomConnectionRequest(
        proto: isMoonlight ? .moonlight : .satellite,
        rawAddress: address,
        rawUdpPort: udpPort
    )
    let result = await model.editConnectionAddress(connectionId: connectionId, request: req)
    if result.outcome == .connectedOrUpdated, let migratedId = result.migratedConnectionId, migratedId != connectionId {
        onMigrated?(migratedId)
    }
    return customConnectionSubmitResult(result.outcome, words: words)
}

func submitCustomConnectionForm(
    _ model: AppModel,
    isMoonlight: Bool,
    address: String,
    udpPort: String,
    words: L10n = .app
) async -> CustomConnectionSubmitResult {
    let req = CustomConnectionRequest(
        proto: isMoonlight ? .moonlight : .satellite,
        rawAddress: address,
        rawUdpPort: udpPort
    )
    let outcome = await model.connectCustomConnection(req)
    return customConnectionSubmitResult(outcome, words: words)
}

func customConnectionSubmitResult(
    _ outcome: CustomConnectionOutcome,
    words: L10n = .app
) -> CustomConnectionSubmitResult {
    switch outcome {
    case .connectedOrUpdated, .openedPairing:
        .succeeded
    case .cancelled:
        .cancelled
    default:
        .failed(customConnectionErrorText(outcome, words: words) ?? "")
    }
}

/// Specific inline error sentence for validation failures and host probe failures (D-83).
func customConnectionErrorText(_ outcome: CustomConnectionOutcome, words: L10n = .app) -> String? {
    switch outcome {
    case .connectedOrUpdated, .openedPairing, .cancelled:
        return nil
    case let .validationFailed(error):
        switch error {
        case .empty: return words.customAddressEmptyError
        case .unbracketedIpv6Port: return words.customAddressUnbracketedIpv6Error
        case .invalidPort: return words.customAddressInvalidPortError
        case .invalidHost: return words.customAddressInvalidHostError
        case .ipv6Unsupported: return words.customAddressSatelliteIpv6Error
        }
    case .invalidUdpPort:
        return words.customAddressInvalidPortError
    case let .unreachable(host, proto, _):
        let software = proto == .satellite ? words.satellite : "Moonlight"
        return words.customConnectionNoAnswer(host, software)
    }
}

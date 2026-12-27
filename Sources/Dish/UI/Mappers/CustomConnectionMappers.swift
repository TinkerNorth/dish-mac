// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

func customConnectionChoice(from proto: CustomConnectionProtocol) -> CustomConnectionProtocolChoice {
    switch proto {
    case .auto: .auto
    case .satellite: .satellite
    case .moonlight: .moonlight
    case .punktfunk: .punktfunk
    }
}

func customConnectionProtocol(from choice: CustomConnectionProtocolChoice) -> CustomConnectionProtocol {
    switch choice {
    case .auto: .auto
    case .satellite: .satellite
    case .moonlight: .moonlight
    case .punktfunk: .punktfunk
    }
}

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
        autoLabel: words.auto,
        satelliteLabel: words.satellite,
        moonlightLabel: words.sunshineApolloLabel,
        punktfunkLabel: words.punktfunkLabel,
        addressLabel: words.address,
        addressPlaceholder: words.hostOrIpPlaceholder,
        defaultPortHint: proto == .auto ? words.customAddressAutoHint : words.customConnectionDefaultPortHint,
        advancedTitle: words.advancedSection,
        udpPortLabel: words.udpPortLabel,
        udpPortPlaceholder: words.defaultUdpPortPlaceholder,
        connectLabel: isSubmitting ? words.connecting : words.connect,
        cancelLabel: words.cancel,
        canSubmit: !trimmed.isEmpty && !isSubmitting,
        canCancel: true,
        showsUdpSection: proto == .auto || proto == .satellite,
        isSubmitting: isSubmitting
    )
}

func customConnectionKitVisual(
    choice: CustomConnectionProtocolChoice,
    draftAddress: String,
    isSubmitting: Bool,
    words: L10n = .app
) -> CustomConnectionFormVisual {
    customConnectionFormVisual(
        proto: customConnectionProtocol(from: choice),
        draftAddress: draftAddress,
        isSubmitting: isSubmitting,
        words: words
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
    choice: CustomConnectionProtocolChoice,
    draftAddress: String,
    isSubmitting: Bool,
    words: L10n = .app
) -> CustomConnectionFormVisual {
    editAddressKitVisual(
        isMoonlight: choice == .moonlight || choice == .punktfunk,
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
        autoLabel: words.auto,
        satelliteLabel: words.satellite,
        moonlightLabel: words.sunshineApolloLabel,
        punktfunkLabel: words.punktfunkLabel,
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
    choice: CustomConnectionProtocolChoice,
    address: String,
    udpPort: String,
    words: L10n = .app,
    onMigrated: (@MainActor (String) -> Void)? = nil
) async -> CustomConnectionSubmitResult {
    let req = CustomConnectionRequest(
        proto: customConnectionProtocol(from: choice),
        rawAddress: address,
        rawUdpPort: udpPort
    )
    let result = await model.editConnectionAddress(connectionId: connectionId, request: req)
    if result.outcome == .connectedOrUpdated, let migratedId = result.migratedConnectionId, migratedId != connectionId {
        onMigrated?(migratedId)
    }
    return customConnectionSubmitResult(result.outcome, words: words)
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
    await submitEditAddressForm(
        model,
        connectionId: connectionId,
        choice: isMoonlight ? .moonlight : .satellite,
        address: address,
        udpPort: udpPort,
        words: words,
        onMigrated: onMigrated
    )
}

func submitCustomConnectionForm(
    _ model: AppModel,
    choice: CustomConnectionProtocolChoice,
    address: String,
    udpPort: String,
    words: L10n = .app
) async -> CustomConnectionSubmitResult {
    let req = CustomConnectionRequest(
        proto: customConnectionProtocol(from: choice),
        rawAddress: address,
        rawUdpPort: udpPort
    )
    let outcome = await model.connectCustomConnection(req)
    return customConnectionSubmitResult(outcome, words: words)
}

func submitCustomConnectionForm(
    _ model: AppModel,
    isMoonlight: Bool,
    address: String,
    udpPort: String,
    words: L10n = .app
) async -> CustomConnectionSubmitResult {
    await submitCustomConnectionForm(
        model,
        choice: isMoonlight ? .moonlight : .satellite,
        address: address,
        udpPort: udpPort,
        words: words
    )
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

/// Specific inline error sentence for validation failures and host probe failures (D-83, D-98).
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
        if proto == .auto {
            return words.customAddressNoAnswerAuto(host)
        }
        let software = switch proto {
        case .satellite: words.satellite
        case .punktfunk: words.punktfunkLabel
        case .moonlight, .auto: words.sunshineApolloLabel
        }
        return words.customConnectionNoAnswer(host, software)
    }
}

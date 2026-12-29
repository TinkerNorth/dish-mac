// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine

@MainActor
func submitEditAddressForm(
    _ connections: ConnectionsStore,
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
    let result = await connections.editConnectionAddress(connectionId: connectionId, request: req)
    if result.outcome == .connectedOrUpdated, let migratedId = result.migratedConnectionId, migratedId != connectionId {
        onMigrated?(migratedId)
    }
    return customConnectionSubmitResult(result.outcome, words: words)
}

@MainActor
func submitEditAddressForm(
    _ connections: ConnectionsStore,
    connectionId: String,
    isMoonlight: Bool,
    address: String,
    udpPort: String,
    words: L10n = .app,
    onMigrated: (@MainActor (String) -> Void)? = nil
) async -> CustomConnectionSubmitResult {
    await submitEditAddressForm(
        connections,
        connectionId: connectionId,
        choice: isMoonlight ? .moonlight : .satellite,
        address: address,
        udpPort: udpPort,
        words: words,
        onMigrated: onMigrated
    )
}

@MainActor
func submitCustomConnectionForm(
    _ connections: ConnectionsStore,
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
    let outcome = await connections.connectCustomConnection(req)
    return customConnectionSubmitResult(outcome, words: words)
}

@MainActor
func submitCustomConnectionForm(
    _ connections: ConnectionsStore,
    isMoonlight: Bool,
    address: String,
    udpPort: String,
    words: L10n = .app
) async -> CustomConnectionSubmitResult {
    await submitCustomConnectionForm(
        connections,
        choice: isMoonlight ? .moonlight : .satellite,
        address: address,
        udpPort: udpPort,
        words: words
    )
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import Foundation

/// The open pairing card: its satellite and where its pairing stands.
package struct OpenPairing: Equatable {
    package let server: DiscoveredServer
    package let attempt: PairingAttempt

    package init(server: DiscoveredServer, attempt: PairingAttempt) {
        self.server = server
        self.attempt = attempt
    }
}

/// Pairing a satellite from its row, both paths at once as the desktops'
/// pairing sheet runs them: the operator request is filed with a fresh
/// client PIN the moment the card opens, and the typed PIN stays usable
/// beside it; whichever lands first opens the session. While the card is
/// open it is the one place its satellite's pairing failures are shown.
package extension AppModel {

    /// Each satellite's pairing as the card shows it.
    var pairingAttempts: [String: PairingAttempt] {
        wifi.pairingAttempts.state
    }

    /// The card to draw, or nil when none is open.
    var openPairing: OpenPairing? {
        guard let server = pairingTarget, let attempt = pairingAttempts[server.id] else { return nil }
        return OpenPairing(server: server, attempt: attempt)
    }

    /// Open the pairing overlay for `server` and file a fresh operator request.
    /// If the same satellite already has an active `.awaiting` request, reveal
    /// the overlay without resetting its 4-digit code.
    func beginPairing(_ server: DiscoveredServer) {
        if pairingTarget?.id == server.id,
           let existing = pairingAttempts[server.id],
           existing.phase == .awaiting
        {
            pairingTarget = server
            pairingOverlayVisible = true
            return
        }
        closeCard(otherThan: server.id)
        wifi.pairWithClientPin(server, clientPin: PairingClient.generateClientPin())
        pairingTarget = server
        pairingOverlayVisible = true
    }

    /// A row's Pair button.
    func beginPairing(serverId: String) {
        guard let server = pairableServer(serverId) else { return }
        beginPairing(server)
    }

    /// The PIN the satellite shows, typed into the card.
    func submitPin(_ serverId: String, pin: String) {
        guard let server = pairableServer(serverId) else { return }
        wifi.pairWithPin(server, pin: pin)
    }

    /// After a decline or an expiry: the old request stops and a guaranteed
    /// fresh 4-digit code is filed.
    func newCode(_ serverId: String) {
        let previousPin = pairingAttempts[serverId]?.clientPin
        guard let server = pairableServer(serverId) else { return }
        wifi.cancelApproval(serverId)
        var freshPin = PairingClient.generateClientPin()
        while freshPin == previousPin {
            freshPin = PairingClient.generateClientPin()
        }
        closeCard(otherThan: server.id)
        wifi.pairWithClientPin(server, clientPin: freshPin)
        pairingTarget = server
        pairingOverlayVisible = true
    }

    /// Temporarily hides the shell pairing overlay while keeping the active
    /// pairing attempt and 4-digit code alive across pages (e.g. PC detail).
    func minimizePairingOverlay() {
        pairingOverlayVisible = false
    }

    /// Re-shows the shell pairing overlay for the active pairing attempt.
    func showPairingOverlay() {
        if pairingTarget != nil {
            pairingOverlayVisible = true
        }
    }

    /// Temporarily hides the shell Moonlight PIN overlay while keeping pairing active (M-16).
    func minimizeMoonlightPinOverlay() {
        moonlightPinOverlayVisible = false
    }

    /// Re-shows the shell Moonlight PIN overlay for the active PIN prompt (M-16).
    func showMoonlightPinOverlay() {
        if moonlightPin != nil {
            moonlightPinOverlayVisible = true
        }
    }

    /// Handles Escape on `WelcomeView` without putting model-state predicates in a SwiftUI View (`ERR-UX-12`).
    /// Returns `true` when an open overlay was dismissed/minimized; `false` when no overlay was active.
    @discardableResult
    func handleWelcomeExitCommand() -> Bool {
        if openPairing != nil, pairingOverlayVisible {
            minimizePairingOverlay()
            return true
        }
        if moonlightPin != nil, moonlightPinOverlayVisible {
            minimizeMoonlightPinOverlay()
            return true
        }
        if customConnectionSheet.isPresented {
            dismissCustomConnectionSheet()
            return true
        }
        return false
    }

    /// Explicit cancel: no poll outlives cancellation.
    func cancelPairing(_ serverId: String) {
        wifi.cancelApproval(serverId)
        if pairingTarget?.id == serverId {
            pairingTarget = nil
            pairingOverlayVisible = true
        }
    }

    /// Explicit teardown helper when an inline surface (such as Setup) ends.
    func leftConnections() {
        guard let open = pairingTarget else { return }
        cancelPairing(open.id)
    }

    internal func observePairing() {
        wifi.pairingAttempts.statePublisher
            .sink { [weak self] attempts in self?.followPairing(attempts) }
            .store(in: &cancellables)
    }

    /// A failure the open card shows is not told twice; one for a satellite
    /// whose card is closed is told like any other.
    internal func reportPairingFailure(serverId: String, _ failure: ConnectionFailure) {
        if pairingTarget?.id == serverId {
            return
        }
        report(failure)
    }

    /// Closes the card when its attempt ends: a session took over, or the
    /// attempt was cancelled.
    private func followPairing(_ attempts: [String: PairingAttempt]) {
        guard let target = pairingTarget, attempts[target.id] == nil else { return }
        pairingTarget = nil
        pairingOverlayVisible = true
    }

    private func closeCard(otherThan id: String) {
        guard let open = pairingTarget, open.id != id else { return }
        cancelPairing(open.id)
    }

    /// The freshest record of a satellite: the pooled connection's, then the
    /// scan's, then the remembered one, then the active pairing target.
    internal func pairableServer(_ id: String) -> DiscoveredServer? {
        let current = pairingTarget?.id == id ? pairingTarget : nil
        let pooled = wifi.get(id)?.server
        let discovered = wifi.discoveredServers.first { $0.id == id }
        let remembered = wifi.remembered().first { $0.id == id }?.toDiscovered()
        return pooled ?? discovered ?? remembered ?? current
    }
}

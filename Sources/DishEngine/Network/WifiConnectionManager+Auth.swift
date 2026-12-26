// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Authentication helpers, trust revocation, and sleep/wake reconnect sweeps
/// for `WifiConnectionManager`.
extension WifiConnectionManager {

    // MARK: - Auth material

    /// The stored pairing key as raw bytes, or nil when absent or malformed,
    /// read off the main actor (`PairingKeyReader`).
    func pairingKeyData(for id: String) async -> Data? {
        let hex = await store.keyReader.pairingKeyHex(for: id)
        return hex.flatMap(pairingKeyBytes)
    }

    /// The `X-Hmac-Proof` header value; empty when no key is stored.
    func proofFor(_ id: String) async -> String {
        guard let key = await pairingKeyData(for: id) else { return "" }
        return SessionCrypto.hmacProofHex(pairingKey: key, deviceId: deviceId)
    }

    /// The one funnel for every trust revocation (a terminal 401, a
    /// close-notify with the `unpaired` reason): drop only the key, park the
    /// row on "Needs pairing", tear the session and stop the retry curve.
    func handleTerminalAuth(_ id: String, loud: Bool) {
        store.forgetKey(for: id)
        markStale(id)
        clearRetry(id)
        connections[id]?.markDisconnected()
        if loud {
            events.send(.failure(.repairNeeded))
        }
    }

    // MARK: - Reconnect sweeps

    /// Reconnect every remembered satellite that is resting and whose retry
    /// is due, skipping PCs the user explicitly disconnected this run or whose
    /// session was replaced. Silent by intent.
    func autoReconnectAll() {
        let now = Self.nowMs()
        for remembered in store.remembered() where isResting(remembered.id) {
            if userDisconnectedIds.contains(remembered.id) {
                continue
            }
            if let throttle = retry[remembered.id], throttle.suppressed || now < throttle.nextRetryAtMs {
                continue
            }
            connect(to: remembered.toDiscovered(), intent: .autoReconnect)
        }
    }

    private func isResting(_ id: String) -> Bool {
        guard let existing = connections[id] else { return true }
        return existing.state == .idle || existing.state == .stale
    }

    /// The machine is about to sleep: every session closes the graceful way
    /// (`DELETE`, as the desktops do on suspend) and its row rests, so the
    /// wake's reconnect is its next attempt. A sleep is not the user asking a
    /// satellite to stay down, so nothing is suppressed.
    func closeSessionsForSleep() {
        let open = connections.values.filter(\.hasSession).map(\.id)
        for id in open.sorted() {
            closeForSleep(id: id)
        }
    }

    /// After a wake, sockets may be dead and addresses moved: resting rows
    /// reconnect now instead of waiting out the backoff curve. Suppressed
    /// rows (a session the satellite replaced) stay parked for the user.
    func resumeAfterWake() {
        for (id, state) in retry where !state.suppressed {
            clearRetry(id)
        }
        autoReconnectAll()
    }

    package func remembered() -> [RememberedWifi] {
        store.remembered()
    }
}

/// A stored key's 32 bytes, from its 64 hex characters.
private func pairingKeyBytes(_ hex: String) -> Data? {
    guard hex.count == 64, let data = hexToBytes(hex), data.count == 32 else { return nil }
    return data
}

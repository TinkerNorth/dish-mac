// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

/// What is missing between this Mac and a satellite it remembers. Nothing, as far as is known, for one
/// without an entry: its key is read when it is used, never to draw a row.
package enum PairingGap: Equatable, Sendable {
    /// The PC turned this Mac away: NOT_PAIRED, BAD_PROOF, or a session closed as unpaired.
    case refused
    /// This Mac holds no key for it, and the PC never had a say in that. `answered` when it was there as it
    /// was last asked, which is how one that no scan reaches is found.
    case noKey(answered: Bool)

    var record: PairingRecord {
        switch self {
        case .refused: .refused
        case .noKey: .unpaired
        }
    }
}

/// How a remembered satellite stands, from its session, what is missing for one, and whether a scan sees it.
func satelliteLink(session: SessionState?, gap: PairingGap?, discovered: Bool) -> LinkState {
    switch session {
    case .live: return .connected
    case .linking: return .connecting
    case .faltering, .stale: return .unstable
    case .idle, nil: break
    }
    switch gap {
    case .refused: return .stale
    case let .noKey(answered): return discovered || answered ? .found : .saved
    case nil: return discovered ? .ready : .saved
    }
}

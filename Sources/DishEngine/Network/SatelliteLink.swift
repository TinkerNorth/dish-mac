// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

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

/// Reachability verdict of an unauthenticated Satellite host probe, distinguishing
/// a rejected TOFU certificate pin from a host that did not answer.
enum HostReachability: Equatable, Sendable {
    case reachable
    case identityChanged
    case unreachable
}

/// The single pure link verdict for any remembered PC (Satellite or Moonlight):
/// the UI chip and the persisted trust record that determines section placement.
struct HostLinkVerdict: Equatable, Sendable {
    let live: LinkState
    let record: PairingRecord
}

/// Pure owner of a PC's link state across both Satellite and Moonlight protocols.
enum HostLinkState {
    /// How a remembered satellite stands, from its session, what is missing for one, and whether a scan sees it.
    static func satellite(session: SessionState?, gap: PairingGap?, discovered: Bool) -> HostLinkVerdict {
        let record = gap?.record ?? .paired
        switch session {
        case .live: return HostLinkVerdict(live: .connected, record: record)
        case .linking: return HostLinkVerdict(live: .connecting, record: record)
        case .faltering, .stale: return HostLinkVerdict(live: .unstable, record: record)
        case .idle, nil: break
        }
        switch gap {
        case .refused: return HostLinkVerdict(live: .stale, record: .refused)
        case let .noKey(answered): return HostLinkVerdict(live: discovered || answered ? .found : .saved, record: .unpaired)
        case nil: return HostLinkVerdict(live: discovered ? .ready : .saved, record: .paired)
        }
    }

    /// How a remembered Moonlight host stands, from its session phase, persisted pairing/refusal,
    /// verification, and discovery. Persisted refusal survives restarts as `.stale` / `.refused`.
    static func moonlight(
        phase: MoonlightSessionPhase,
        paired: Bool,
        refused: Bool = false,
        verified: Bool,
        discovered: Bool
    ) -> HostLinkVerdict {
        let restingRecord: PairingRecord = refused ? .refused : (paired ? .paired : .unpaired)
        switch phase {
        case .streaming:
            return HostLinkVerdict(live: .connected, record: .paired)
        case .checkingInfo, .launching, .rtsp, .controlConnecting:
            return HostLinkVerdict(live: .connecting, record: restingRecord)
        case .failed(.dropped):
            return HostLinkVerdict(live: .unstable, record: .paired)
        case .failed(.trustLost), .failed(.hostReplaced):
            return HostLinkVerdict(live: .stale, record: .refused)
        case .failed(.notPaired):
            return HostLinkVerdict(live: .found, record: .unpaired)
        case .idle, .failed:
            break
        }
        if refused {
            return HostLinkVerdict(live: .stale, record: .refused)
        }
        guard discovered || verified else {
            return HostLinkVerdict(live: .saved, record: restingRecord)
        }
        return HostLinkVerdict(live: paired ? .ready : .found, record: restingRecord)
    }
}

/// How a remembered satellite stands, from its session, what is missing for one, and whether a scan sees it.
func satelliteLink(session: SessionState?, gap: PairingGap?, discovered: Bool) -> LinkState {
    HostLinkState.satellite(session: session, gap: gap, discovered: discovered).live
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// What the manager tells the app, as data; the app words each case.
package enum MoonlightConnectionEvent: Equatable {
    case pairingPinReady(host: MoonlightHost, pin: String)
    case paired(MoonlightHost)
    case pairingFailed(host: MoonlightHost, reason: MoonlightPairingFailure)
    case hostReplaced(MoonlightHost)
    case appAlreadyRunning(host: MoonlightHost, resumable: Bool)
    case rejoinRefused(MoonlightHost)
    case launchRefused(host: MoonlightHost, message: String)
    case setupFailed(MoonlightHost)
    case hostFull(MoonlightHost)
    case endedByHost(MoonlightHost)
    case appCloseRequested(MoonlightHost)
    case noHostAnswered(address: String)
    case noAppsAvailable(MoonlightHost)
    case appRemoved(host: MoonlightHost, appName: String)
}

/// Why a pairing did not end in trust: which phase gave up, how, and the
/// host's own words when it had any.
package struct MoonlightPairingFailure: Equatable {
    package enum Kind: Equatable {
        case noIdentity
        case noCertificate
        case noChallengeResponse
        case noPairingSecret
        case hostNotAuthentic
        case notConfirmed
    }

    package var phase: Int
    package var kind: Kind
    package var httpStatus: Int
    package var hostSaid: String

    package init(phase: Int, kind: Kind, httpStatus: Int, hostSaid: String) {
        self.phase = phase
        self.kind = kind
        self.httpStatus = httpStatus
        self.hostSaid = hostSaid
    }
}

enum MoonlightTrustState: Equatable {
    case checking
    case paired
    case notPaired
    case unreachable
    case remembered
    case trustLost
    case replaced
}

struct MoonlightProbe: Equatable {
    var trust: MoonlightTrustState = .checking
    var apps: [MoonlightApp] = []
    var appsFetched = false
    var appsFailed = false
    var currentGame = 0

    static let forgotten = MoonlightProbe(trust: .notPaired)
}

struct MoonlightPadRequest: Equatable {
    var slotId: String
    var announced: MoonlightAnnouncedPad
}

enum MoonlightCustomProbeOutcome: Equatable {
    case connectedOrUpdated
    case migrated(from: String, to: String)
    case pairingStarted
    case unreachable(address: String)
    case cancelled
}

typealias MoonlightPairingIdentity = MoonlightClientIdentity & MoonlightSignatureVerifier

/// One attempt at a host's session, from the first probe to teardown.
final class MoonlightSessionAttempt {
    var probe = MoonlightProbe()
    var appId = ""
    var appName = ""
    var rikey = Data()
    var rikeyId: Int32 = 0
    var rtsp: MoonlightRtspStepping?
    var session: MoonlightLiveSession?
    var pinger: MoonlightMediaPinger?
    /// Resolved IPv4 literal for this stream attempt, shared across control,
    /// media pings, video, and audio without repeating name resolution (`MAC-18`).
    var resolvedAddress: String?
    var launched = false
    var wentLive = false
    var lastPadLeftLive = false
    var preserveAppOnTeardown = false
    var preferResume = false
    var hostMessage = ""

    deinit {
        wipeKey()
    }

    func wipeKey() {
        guard !rikey.isEmpty else { return }
        rikey.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                secureZero(base, count: raw.count)
            }
        }
        rikey = Data()
    }
}

/// Consolidated non-observable Combine state subjects owned by `MoonlightConnectionManager`.
@MainActor
final class MoonlightManagerPublishers {
    let connections = CurrentValueSubject<[String: MoonlightConnection], Never>([:])
    let discoveredHosts = CurrentValueSubject<[MoonlightHost], Never>([])
    let isScanning = CurrentValueSubject<Bool, Never>(false)
    let isDiscoveryActive = CurrentValueSubject<Bool, Never>(false)
    let localNetworkDenied = CurrentValueSubject<Bool, Never>(false)
    let verifiedHostIds = CurrentValueSubject<Set<String>, Never>([])
    let sessionHostIds = CurrentValueSubject<Set<String>, Never>([])
    let pairingInFlight = CurrentValueSubject<Set<String>, Never>([])
    let rememberedHosts = CurrentValueSubject<[RememberedMoonlightHost], Never>([])
    let hostFacts = CurrentValueSubject<[String: MoonlightServerInfo], Never>([:])
    let hostApps = CurrentValueSubject<[String: [MoonlightApp]], Never>([:])
}

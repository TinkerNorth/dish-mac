// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation

/// What `WifiConnectionManager` tells the app: a satellite that wants a PIN,
/// or a failure the user may need to hear about.
package enum ConnectionEvent: Equatable {
    case pairingRequired(DiscoveredServer)
    case failure(ConnectionFailure)
    case pairingFailed(serverId: String, failure: ConnectionFailure)
}

/// Hosts whose presented TLS certificate mismatched the stored TOFU pin.
final class PinMismatchLog: Sendable {
    private let box = TrackedLock<Set<String>>([], "wifi.pinMismatch")

    func record(_ host: String) {
        box.withLock { _ = $0.insert(host) }
    }

    func consume(_ host: String) -> Bool {
        box.withLock { $0.remove(host) != nil }
    }
}

enum ConnectIntent {
    case userInitiated
    case autoReconnect
    case retryAfterDeath
}

struct SatelliteSessionClose {
    let id: String
    let server: DiscoveredServer
    let connectionId: String
}

struct SatelliteEndpoint {
    let ip: String
    let httpPort: Int
}

struct SatelliteApprovalPolling {
    let intervalMs: Int
    /// By `clock`: what each question costs counts too.
    let timeoutMs: Int
    var clock: any ClockPort = SystemClock()

    static let standard = SatelliteApprovalPolling(intervalMs: 2000, timeoutMs: 120_000)
}

enum SatelliteScanTrigger {
    case user
    case wake
    case pageOpened
}

struct SatelliteRetryState {
    var attempt = 0
    var nextRetryAtMs: Int64 = 0
    var suppressed = false
}

enum SatelliteCustomProbeOutcome: Equatable {
    case connectedOrUpdated
    case needsPairing(DiscoveredServer)
    case ipv6Unsupported
    case unreachable(detail: String)
    case cancelled
}

struct SatelliteSessionGrant: Equatable {
    let connectionId: String
    let tokenHex: String
    let saltHex: String
}

enum SatelliteOpenOutcome: Equatable {
    case unauthorized
    case versionMismatch(supported: Int, supportedMin: Int)
    case refused
    case granted(SatelliteSessionGrant)
}

enum SatelliteOfferStep: Equatable {
    case retryLower
    case failed(ConnectionFailure)
}

struct SatelliteOpenedSession {
    let grant: SatelliteSessionGrant
    let response: SessionResponse
    let sent: [SubmittedSlot]
    let session: UUID
}

/// A registration traveling in a slot PUT or session PUT; only the first answer settles it.
struct SubmittedSlot {
    enum Origin { case session, controller }

    let requestId = UUID()
    let origin: Origin
    let slotId: String
    let descriptor: ControllerDescriptor

    @MainActor
    func isCurrent(on conn: WifiConnection) -> Bool {
        conn.slotRequests[descriptor.ctrlIdx]?.requestId == requestId
    }

    @MainActor
    func matches(_ conn: WifiConnection) -> Bool {
        conn.descriptor(for: slotId) == descriptor
    }
}

struct SatelliteScanResult {
    let broadcast: [DiscoveredServer]
    let mdns: [DiscoveredServer]
    let localNetworkDenied: Bool

    init(broadcast: [DiscoveredServer], mdns: [DiscoveredServer], localNetworkDenied: Bool = false) {
        self.broadcast = broadcast
        self.mdns = mdns
        self.localNetworkDenied = localNetworkDenied
    }

    init(broadcast: [DiscoveredServer], mdns: BonjourScan.Outcome<DiscoveredServer>, localNetworkDenied: Bool) {
        self.init(
            broadcast: broadcast,
            mdns: mdns.found,
            localNetworkDenied: localNetworkDenied || mdns.localNetworkDenied
        )
    }

    var merged: [DiscoveredServer] {
        mergeDiscovered(broadcast: broadcast, mdns: mdns)
    }

    var failure: ConnectionFailure? {
        if localNetworkDenied {
            return .localNetworkDenied
        }
        return merged.isEmpty ? .noServersFound : nil
    }
}

struct SatelliteDiscoveryPaths {
    static let defaultProbeIntervalNs: UInt64 = 12_000_000_000

    let scan: @Sendable () async -> SatelliteScanResult
    let broadcast: @Sendable () async -> [DiscoveredServer]
    let startMdns: (@Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle)?
    let checkDenied: @Sendable () async -> Bool
    let probeIntervalNs: UInt64

    init(
        scan: @escaping @Sendable () async -> SatelliteScanResult,
        broadcast: (@Sendable () async -> [DiscoveredServer])? = nil,
        startMdns: (@Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle)? = nil,
        checkDenied: (@Sendable () async -> Bool)? = nil,
        probeIntervalNs: UInt64 = SatelliteDiscoveryPaths.defaultProbeIntervalNs
    ) {
        self.scan = scan
        self.broadcast = broadcast ?? { await scan().broadcast }
        self.startMdns = startMdns
        self.checkDenied = checkDenied ?? { await scan().localNetworkDenied }
        self.probeIntervalNs = probeIntervalNs
    }

    /// Asks nobody and hears nothing: a manager built outside the app.
    static let none = SatelliteDiscoveryPaths { SatelliteScanResult(broadcast: [], mdns: []) }

    static let live = SatelliteDiscoveryPaths(
        scan: {
            async let broadcast = LANDiscovery.discoverAsync(port: LANDiscovery.defaultPort)
            async let mdns = MdnsBrowser.discover()
            async let refused = LocalNetworkProbe.isDenied(gateway: LocalNetworkProbe.defaultGateway())
            return await SatelliteScanResult(broadcast: broadcast, mdns: mdns, localNetworkDenied: refused)
        },
        broadcast: {
            await LANDiscovery.discoverAsync(port: LANDiscovery.defaultPort)
        },
        startMdns: { onUpdate in
            MdnsBrowser.browseContinuously(onUpdate: onUpdate)
        },
        checkDenied: {
            await LocalNetworkProbe.isDenied(gateway: LocalNetworkProbe.defaultGateway())
        }
    )
}

/// Consolidated non-observable Combine state subjects owned by `WifiConnectionManager`.
@MainActor
final class SatelliteManagerPublishers {
    let connections = CurrentValueSubject<[String: WifiConnection], Never>([:])
    let discoveredServers = CurrentValueSubject<[DiscoveredServer], Never>([])
    let isScanning = CurrentValueSubject<Bool, Never>(false)
    let isDiscoveryActive = CurrentValueSubject<Bool, Never>(false)
    let localNetworkDenied = CurrentValueSubject<Bool, Never>(false)
    let pairingInFlight = CurrentValueSubject<Set<String>, Never>([])
    let anyControllerRegistering = CurrentValueSubject<Bool, Never>(false)
    let pairingGaps = CurrentValueSubject<[String: PairingGap], Never>([:])
}

func mergeDiscovered(broadcast: [DiscoveredServer], mdns: [DiscoveredServer]) -> [DiscoveredServer] {
    var byId: [String: DiscoveredServer] = [:]
    for var server in broadcast {
        server.source = .broadcast
        byId[server.id] = server
    }
    for var server in mdns {
        let heardOnBothPaths = byId[server.id] != nil
        server.source = heardOnBothPaths ? .both : .mdns
        byId[server.id] = server
    }
    return byId.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
}

func catalogSlugs(_ catalog: CatalogDTO?) -> [Int: String] {
    Dictionary((catalog?.controllerTypes ?? []).map { ($0.id, $0.slug) }) { first, _ in first }
}

func sessionSlot(_ descriptor: ControllerDescriptor, record: String?, answer: SlotApplyAnswer?, slugs: [Int: String]) -> BundleSessionSlot {
    BundleSessionSlot(
        index: descriptor.ctrlIdx,
        record: record,
        requestedType: controllerTypeName(Int(descriptor.type), slugs: slugs),
        appliedType: answer.map { controllerTypeName($0.appliedType, slugs: slugs) },
        backend: answer?.backend,
        result: answer?.result,
        touchpadMode: descriptor.touchpadMode.wireName
    )
}

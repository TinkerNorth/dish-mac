// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Network

// MARK: - Server / protocol DTOs (names match Android Models.kt)

/// Which discovery path surfaced a satellite. mDNS / Bonjour is the modern
/// path; `broadcast` is the legacy UDP beacon; `both` means it answered on
/// each. Not on the wire — assigned client-side by the discovery merge.
package enum DiscoverySource: String, Codable, Hashable, Sendable {
    case broadcast
    case mdns
    case both
    /// Typed in by the user (`DiscoveredServer.manual`) — the escape hatch
    /// when Local Network permission is denied or the LAN drops multicast.
    case manual
}

package struct DiscoveredServer: Codable, Hashable, Identifiable, Sendable {
    package var name = ""
    package var ip = ""
    package var udpPort = 9876
    /// HTTPS client API port (TLS, self-signed). Pairing and the connection
    /// API now share this single port; mDNS advertises it under both the
    /// `pair` and `http` TXT keys.
    package var pairPort = 9443
    package var httpPort = 9443
    /// Stable per-install satellite identity from the beacon (`machineId`) /
    /// mDNS TXT (`mid`). Empty for satellites that predate it. Protocol-1
    /// keys remembered satellites on this — never on ip/port — see `id`
    /// (contract §Identity).
    package var machineId = ""
    /// Learned or mDNS-advertised MAC address for zero-config Wake-on-LAN (D-101).
    package var macAddress: String?
    /// Discovery path this server was heard on. Excluded from `CodingKeys`
    /// (not a wire field); stays `.broadcast` when decoded from a beacon.
    package var source: DiscoverySource = .broadcast

    /// The stable identity a dish keys a satellite on. Prefers `machineId`
    /// (survives DHCP address changes), falls back to ip:udpPort for older
    /// satellites that don't advertise one. Both discovery paths, the
    /// connection pool and the remembered store key on this, so one physical
    /// receiver collapses to a single entry instead of one row per IP.
    /// Mirrors dish-linux `DiscoveredServer::id()` / dish-android stableKey.
    package var id: String {
        machineId.isEmpty ? "wifi:\(ip):\(udpPort)" : "mid:\(machineId)"
    }

    package init(
        name: String = "",
        ip: String = "",
        udpPort: Int = 9876,
        pairPort: Int = 9443,
        httpPort: Int = 9443,
        machineId: String = "",
        macAddress: String? = nil,
        source: DiscoverySource = .broadcast
    ) {
        self.name = name
        self.ip = ip
        self.udpPort = udpPort
        self.pairPort = pairPort
        self.httpPort = httpPort
        self.machineId = machineId
        self.macAddress = macAddress
        self.source = source
    }

    /// The satellite server's discovery beacon omits `ip` (the recipient observes
    /// it from the packet source), so the auto-synthesized Decodable — which
    /// fails on any missing key regardless of default values — is replaced with
    /// one that falls back to each field's default when absent. See
    /// `satellite/src/net/discovery.cpp` for the wire format.
    private enum CodingKeys: String, CodingKey {
        case name, ip, udpPort, pairPort, httpPort, machineId, macAddress
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        ip = try container.decodeIfPresent(String.self, forKey: .ip) ?? ""
        udpPort = try container.decodeIfPresent(Int.self, forKey: .udpPort) ?? 9876
        pairPort = try container.decodeIfPresent(Int.self, forKey: .pairPort) ?? 9443
        httpPort = try container.decodeIfPresent(Int.self, forKey: .httpPort) ?? 9443
        machineId = try container.decodeIfPresent(String.self, forKey: .machineId) ?? ""
        macAddress = try container.decodeIfPresent(String.self, forKey: .macAddress)
    }

    /// Manual "add by address" entry — the escape hatch when discovery is
    /// dead (Local Network permission denied, multicast-blocked LAN): an
    /// IPv4 literal with an optional `:udpPort`, seeding the legacy
    /// `wifi:<ip>:<port>` identity the pool and store already support. Nil
    /// on anything else — the UDP data plane dials IPv4 literals only
    /// (`inet_pton`), exactly like the discovery beacon's `ip`.
    package static func manual(from input: String) -> DiscoveredServer? {
        guard case let .success(parsed) = CustomConnectionAddressParser.parse(input),
              !parsed.isIpv6,
              IPv4Address(parsed.host) != nil else { return nil }
        return DiscoveredServer(name: "", ip: parsed.host, udpPort: parsed.port ?? 9876, source: .manual)
    }
}

struct PairResponse: Codable {
    var ok = false
    /// Path B: the request is parked awaiting operator approval on the
    /// satellite; poll `GET /api/pair/status` for the outcome (contract
    /// §Pairing).
    var pending = false
    var error: String?
    var code: String?
    var retryAfterSec: Int?
    var sharedKey: String?
    /// Echoed by the server on every pairing response; absent means 1
    /// (contract §Versioning).
    var protocolVersion = ProtocolConstants.protocolVersionWhenAbsent
    /// A 409 body's range (`supported`, `supportedMin`); 0 when absent.
    var supportedProtocol = 0
    var supportedProtocolMin = 0
    /// HTTP status of the exchange (0 = the transport never produced a
    /// response). Client-side, not on the wire — lets the manager spot a 409
    /// version mismatch without re-reading the body.
    var httpStatus = 0
    /// True iff we received any JSON body from the server. False for synthesized
    /// failure responses (socket / connect / send errors). Not on the wire — the
    /// server never sends this field; it's set client-side by `PairingClient`.
    var reachable = false

    private enum CodingKeys: String, CodingKey {
        case ok, pending, error, code, retryAfterSec, sharedKey, protocolVersion
        case supportedProtocol = "supported"
        case supportedProtocolMin = "supportedMin"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        pending = try container.decodeIfPresent(Bool.self, forKey: .pending) ?? false
        self.error = try container.decodeIfPresent(String.self, forKey: .error)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        retryAfterSec = try container.decodeIfPresent(Int.self, forKey: .retryAfterSec)
        sharedKey = try container.decodeIfPresent(String.self, forKey: .sharedKey)
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
            ?? ProtocolConstants.protocolVersionWhenAbsent
        supportedProtocol = try container.decodeIfPresent(Int.self, forKey: .supportedProtocol) ?? 0
        supportedProtocolMin = try container.decodeIfPresent(Int.self, forKey: .supportedProtocolMin) ?? 0
    }

    init(
        ok: Bool = false,
        pending: Bool = false,
        error: String? = nil,
        code: String? = nil,
        retryAfterSec: Int? = nil,
        sharedKey: String? = nil,
        protocolVersion: Int = ProtocolConstants.protocolVersionWhenAbsent,
        httpStatus: Int = 0,
        reachable: Bool = false,
        supportedProtocol: Int = 0,
        supportedProtocolMin: Int = 0
    ) {
        self.ok = ok
        self.pending = pending
        self.error = error
        self.code = code
        self.retryAfterSec = retryAfterSec
        self.sharedKey = sharedKey
        self.protocolVersion = protocolVersion
        self.httpStatus = httpStatus
        self.reachable = reachable
        self.supportedProtocol = supportedProtocol
        self.supportedProtocolMin = supportedProtocolMin
    }
}

// (Protocol-0's `ConnectResponse` is deleted: the session handshake is the
// declarative PUT and its `SessionResponse` DTO in Network/RestModels.swift.)

// MARK: - UI-level aggregation (matches ConnectionHub.kt shapes)

/// UI-facing link state for one connection. This is the chip a row renders;
/// combines the "Pairing" axis (do we hold a key, and did the PC refuse it?)
/// and the live "Presence" axis (do we see it / is the session up?).
///
/// Internally a Satellite session also has `SessionState` (the wire-level
/// presence axis only); `LinkState` is derived from that, the `PairingGap`
/// and discovery by `satelliteLink`, and a Moonlight host's by
/// `MoonlightDesire.linkState`.
///
/// | LinkState   | Pairing axis    | Presence axis    | User-facing chip |
/// |-------------|-----------------|------------------|------------------|
/// | `.found`    | no key          | seen             | "Found"          |
/// | `.stale`    | refused         | any              | "Needs pairing"  |
/// | `.saved`    | any but refused | absent           | "Offline"        |
/// | `.ready`    | paired          | seen, no session | "Ready"          |
/// | `.connecting` | any           | linking, pairing | "Connecting…"    |
/// | `.connected`  | paired        | live             | "Online"         |
/// | `.unstable`   | paired        | faltering/stale  | "Unsteady"       |
///
/// **`.stale`** enters when the PC turns this Mac away, and then only: a
/// terminal 401 (NOT_PAIRED / BAD_PROOF) on any authed route or an
/// authenticated close-notify(unpaired) — both funnel through
/// `handleTerminalAuth`, which drops only the key (gaps G6/G15). A PC whose
/// key this Mac lost, or never had, is `.found`.
///
/// **`.unstable`** enters from `SessionState.faltering` (2 consecutive
/// missed heartbeat acks — contract §Liveness) and from
/// `SessionState.stale`, the death→silent-retry backoff window (gap G15).
package enum LinkState { case found, stale, saved, ready, connecting, connected, unstable }

package extension LinkState {
    /// Nothing runs over it until the person pairs.
    var needsPairing: Bool {
        self == .found || self == .stale
    }
}

/// What this Mac holds of a PC. The chip does not say: one out of reach reads "Offline" and one on its way
/// "Connecting…", paired or not.
package enum PairingRecord: Sendable {
    /// Only a scan knows it, so there is nothing to forget.
    case none
    /// On the list without a key: it was never paired, or the key is lost.
    case unpaired
    /// It was paired, and the PC has turned this Mac away since.
    case refused
    case paired
}

/// A connection as data: who it is, where it lives, and how its link stands.
/// The words a row shows (its title and its address line) are the app's.
package struct ConnectionSummary: Identifiable, Hashable {
    package let id: String
    /// The advertised name; empty when the beacon or the host carried none.
    package let name: String
    /// The IPv4 address or host name it is reached at.
    package let address: String
    /// A satellite's UDP port; nil for a Moonlight host.
    package let udpPort: Int?
    package let live: LinkState
    package let boundSlotId: String?
    /// What the last negotiation said about the satellite's protocol version.
    package var compat: ProtocolCompat
    /// The kind of link, for the tier cue: a satellite, or a Moonlight host.
    package var kind: ConnectionKind
    /// Every slot bound to this connection: a satellite's in the order of the
    /// controller indices they hold. `boundSlotId` is the first.
    package var boundSlotIds: [String]
    /// Receiver's dynamic slot ceiling: up to 16 on Satellite, 4 on Moonlight, 1 on Bluetooth (D-66).
    package var maxControllers: Int
    /// Aggregate slots held by other clients (`totalActiveControllers - popcount(activeBitmap)`, D-66).
    package var otherSlots: Int
    /// Session mouse-control grant & protocol deny reason (`disabledByHost` vs `notSupported`).
    package var mouseControlGranted: Bool
    package var mouseControlDenyReason: String?
    package var mouseControlSupported: Bool
    package var mouseControlAvailable: Bool
    /// Windows UIPI `MSG_POINTER_REFUSED` (0x0017) state.
    package var pointerRefused: Bool
    /// Settled protocol version while live (0 when idle).
    package var settledProtocolVersion: Int
    /// Receiver version string from probe, if known.
    package var serverVersion: String
    /// Receiver backend hapticAudio capability from probe.
    package var hapticAudioAvailable: Bool
    /// Pinned TOFU SHA-256 certificate fingerprint hex, if stored.
    package var tofuFingerprint: String?
    /// Last authenticated close reason, if session closed remotely.
    package var lastCloseReason: CloseReason?
    /// True when the last session attempt returned HTTP 503 (`P24`).
    package var pcBusy: Bool
    /// True when TOFU verification rejected a changed certificate (`P14`).
    package var identityChanged: Bool
    /// Low-frequency structural flag: true while a `.connecting` Satellite is
    /// parked on a reconnect backoff schedule (`P11` — "Connection lost" +
    /// "Reconnect now"), leaving the 1 Hz countdown string in `HostTelemetryStore`.
    package var isRetrying: Bool
    /// True while a live Satellite's virtual-controller backend is unavailable
    /// (missing driver, macOS stub `"none"`, `.backendUnavailable` apply denial,
    /// or a closed bus with active controllers). False while idle and healthy.
    package var backendUnavailable: Bool
    /// Protocols detected on the same physical PC after LAN IP/MAC deduplication (D-98).
    package var availableProtocols: [HostProtocolKind]
    /// Detected server product for Moonlight/GameStream family hosts (Apollo, Vibepollo, Sunshine, Wolf, Punktfunk).
    package var vendor: MoonlightVendorKind?
    /// Learned or user-supplied MAC address enabling Wake-on-LAN (D-101).
    package var macAddress: String?
    /// Optional user protocol override inside `Connection Detail › Advanced`.
    package var preferredProtocol: HostProtocolKind?
    /// Host power sleep capability & permission (Protocol 7 `GET /api/host`, D-101).
    package var sleepSupported: Bool
    package var sleepAllowed: Bool
    /// Protocol 7 Desktop Mode keyboard & clipboard grants.
    package var keyboardControlGranted: Bool
    package var clipboardGranted: Bool
    package var record: PairingRecord
    /// Non-winning connection IDs merged into this unified physical PC row (D-98).
    package var alternateIds: [String]

    package init(
        id: String,
        name: String,
        address: String = "",
        udpPort: Int? = nil,
        live: LinkState,
        boundSlotId: String?,
        compat: ProtocolCompat = .unknown,
        kind: ConnectionKind = .satellite,
        boundSlotIds: [String] = [],
        maxControllers: Int? = nil,
        otherSlots: Int = 0,
        mouseControlGranted: Bool = false,
        mouseControlDenyReason: String? = nil,
        mouseControlSupported: Bool = false,
        mouseControlAvailable: Bool = false,
        pointerRefused: Bool = false,
        settledProtocolVersion: Int = 0,
        serverVersion: String = "",
        hapticAudioAvailable: Bool = false,
        tofuFingerprint: String? = nil,
        lastCloseReason: CloseReason? = nil,
        pcBusy: Bool = false,
        identityChanged: Bool = false,
        isRetrying: Bool = false,
        backendUnavailable: Bool = false,
        availableProtocols: [HostProtocolKind] = [],
        vendor: MoonlightVendorKind? = nil,
        macAddress: String? = nil,
        preferredProtocol: HostProtocolKind? = nil,
        sleepSupported: Bool = false,
        sleepAllowed: Bool = false,
        keyboardControlGranted: Bool = false,
        clipboardGranted: Bool = false,
        record: PairingRecord = .paired,
        alternateIds: [String] = []
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.udpPort = udpPort
        self.live = live
        self.boundSlotId = boundSlotId
        self.compat = compat
        self.kind = kind
        self.boundSlotIds = boundSlotIds.isEmpty ? boundSlotId.map { [$0] } ?? [] : boundSlotIds
        self.maxControllers = maxControllers ?? Self.defaultMaxControllers(for: kind)
        self.otherSlots = otherSlots
        self.mouseControlGranted = mouseControlGranted
        self.mouseControlDenyReason = mouseControlDenyReason
        self.mouseControlSupported = mouseControlSupported
        self.mouseControlAvailable = mouseControlAvailable
        self.pointerRefused = pointerRefused
        self.settledProtocolVersion = settledProtocolVersion
        self.serverVersion = serverVersion
        self.hapticAudioAvailable = hapticAudioAvailable
        self.tofuFingerprint = tofuFingerprint
        self.lastCloseReason = lastCloseReason
        self.pcBusy = pcBusy
        self.identityChanged = identityChanged
        self.isRetrying = isRetrying
        self.backendUnavailable = backendUnavailable
        if availableProtocols.isEmpty {
            self.availableProtocols = switch kind {
            case .satellite: [.satellite]
            case .moonlight: [vendor == .punktfunk ? .punktfunk : .moonlight]
            case .bluetooth: []
            }
        } else {
            self.availableProtocols = availableProtocols
        }
        self.vendor = vendor
        self.macAddress = macAddress
        self.preferredProtocol = preferredProtocol
        self.sleepSupported = sleepSupported
        self.sleepAllowed = sleepAllowed
        self.keyboardControlGranted = keyboardControlGranted
        self.clipboardGranted = clipboardGranted
        self.record = record
        self.alternateIds = alternateIds
    }

    /// Whether one more slot may bind here: honours the receiver's dynamic
    /// `maxControllers` (up to 16 on Satellite, 4 on Moonlight, 1 on Bluetooth).
    package var hasRoomForAnotherSlot: Bool {
        switch kind {
        case .satellite: boundSlotIds.count < maxControllers
        case .moonlight: boundSlotIds.count < MoonlightProtocol.maxPads
        case .bluetooth: boundSlotIds.isEmpty
        }
    }

    private static func defaultMaxControllers(for kind: ConnectionKind) -> Int {
        switch kind {
        case .satellite: ProtocolConstants.maxControllersPerConnection
        case .moonlight: MoonlightProtocol.maxPads
        case .bluetooth: 1
        }
    }
}

// MARK: - Persisted remembered connection (matches RememberedWifi)

package struct RememberedWifi: Codable, Hashable, Identifiable {
    package let id: String
    var name: String
    var ip: String
    var udpPort: Int
    var pairPort: Int
    var httpPort: Int
    /// Persisted machineId so a remembered satellite that changes IP keeps its
    /// identity (`id` is already the machineId-preferring stable key). Empty
    /// for rows persisted before protocol-1 — they still load (see the lenient
    /// decoder) and are upgraded in place by `ConnectionStore.remember` the
    /// first time the box is seen with a stable id.
    var machineId: String
    var macAddress: String?

    init(
        id: String,
        name: String,
        ip: String,
        udpPort: Int,
        pairPort: Int,
        httpPort: Int,
        machineId: String = "",
        macAddress: String? = nil
    ) {
        self.id = id
        self.name = name
        self.ip = ip
        self.udpPort = udpPort
        self.pairPort = pairPort
        self.httpPort = httpPort
        self.machineId = machineId
        self.macAddress = macAddress
    }

    /// Rows persisted before protocol-1 lack `machineId`; the synthesized
    /// decoder would reject them wholesale, silently forgetting every saved
    /// satellite on upgrade. Fall back to "" instead.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        ip = try container.decode(String.self, forKey: .ip)
        udpPort = try container.decode(Int.self, forKey: .udpPort)
        pairPort = try container.decode(Int.self, forKey: .pairPort)
        httpPort = try container.decode(Int.self, forKey: .httpPort)
        machineId = try container.decodeIfPresent(String.self, forKey: .machineId) ?? ""
        macAddress = try container.decodeIfPresent(String.self, forKey: .macAddress)
    }

    package func toDiscovered() -> DiscoveredServer {
        DiscoveredServer(
            name: name,
            ip: ip,
            udpPort: udpPort,
            pairPort: pairPort,
            httpPort: httpPort,
            machineId: machineId,
            macAddress: macAddress
        )
    }
}

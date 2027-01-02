// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// MAC-31: typing an address a scan already lists reuses its canonical identity
/// instead of minting a duplicate card or leaving an orphaned legacy ID behind.
@MainActor
final class ManualAddressDeduplicationTests: XCTestCase {

    func testManualSatelliteAddressAdoptsDiscoveredMachineIdAndMetadata() {
        let scanned = DiscoveredServer(
            name: "Living Room",
            ip: "192.0.2.50",
            udpPort: 9876,
            pairPort: 9443,
            httpPort: 9443,
            machineId: "living-room-mid",
            macAddress: "AA:BB:CC:DD:EE:FF",
            source: .mdns
        )
        let candidate = ManualAddressDeduplication.resolveSatelliteCandidate(
            host: "192.0.2.50",
            resolvedIp: "192.0.2.50",
            controlPort: 9443,
            udpPort: 9876,
            remembered: [],
            discovered: [scanned],
            pooled: []
        )
        XCTAssertEqual(candidate.id, scanned.id, "must adopt discovered mid: identity instead of minting wifi:")
        XCTAssertEqual(candidate.name, "Living Room")
        XCTAssertEqual(candidate.macAddress, "AA:BB:CC:DD:EE:FF")
    }

    func testManualSatelliteScanThenCustomProbeKeepsSingleIdentityInHub() async {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let scanned = DiscoveredServer(
            name: "Studio PC",
            ip: "192.0.2.60",
            udpPort: 9876,
            pairPort: 9443,
            httpPort: 9443,
            machineId: "studio-mid",
            source: .broadcast
        )
        let transport = StubHTTPTransport { request in
            StubHTTPTransport.json(401, #"{"status":"auth_required"}"#, for: request)
        }
        let wifi = WifiConnectionManager(
            store: store,
            discovery: WifiConnectionManager.DiscoveryPaths(
                scan: { SatelliteScanResult(broadcast: [scanned], mdns: [], localNetworkDenied: false) },
                broadcast: { [scanned] },
                checkDenied: { false }
            )
        )
        wifi.pairing = PairingClient(transport: transport)
        wifi.http = HTTPClient(transport: transport)
        wifi.publishScan([scanned], localNetworkDenied: false, finishSweep: true)
        let hub = ConnectionHub(wifi: wifi, store: store, ticker: ManualTicker())

        let outcome = await wifi.probeAndConnectCustom(
            host: "192.0.2.60",
            controlPort: 9443,
            udpPort: 9876,
            isIpv6: false
        )
        guard case let .needsPairing(candidate) = outcome else {
            XCTFail("expected .needsPairing, got \(outcome)")
            return
        }
        XCTAssertEqual(candidate.id, scanned.id, "pairing candidate must carry the scan's canonical mid: ID")
        XCTAssertNil(wifi.connections["wifi:192.0.2.60:9876"], "must not pool a duplicate wifi: ghost entry")
        XCTAssertEqual(hub.discoveredConnections.map(\.id), [scanned.id])
    }

    func testSatelliteScanCollapsesPriorIdleManualGhostInPool() async {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let legacy = DiscoveredServer(name: "192.0.2.70", ip: "192.0.2.70", udpPort: 9876, machineId: "")
        let scanned = DiscoveredServer(name: "Den", ip: "192.0.2.70", udpPort: 9876, machineId: "den-70")

        let wifi = WifiConnectionManager(
            store: store,
            discovery: WifiConnectionManager.DiscoveryPaths(
                scan: { SatelliteScanResult(broadcast: [scanned], mdns: [], localNetworkDenied: false) },
                broadcast: { [scanned] },
                checkDenied: { false }
            )
        )
        store.remember(legacy)
        _ = wifi.pooledConnection(for: legacy)
        XCTAssertNotNil(wifi.connections[legacy.id])

        // Scan arrives with stable machineId: collapses both ConnectionStore row and idle pooled ghost.
        wifi.startDiscovery()
        let collapsed = await waitUntil {
            wifi.connections[legacy.id] == nil && store.remembered().map(\.id) == [scanned.id]
        }
        XCTAssertTrue(collapsed, "idle legacy wifi: ghost must be evicted and remembered row upgraded")
    }

    func testManualMoonlightHostnameMatchingScannedIpReusesCanonicalIdentity() {
        let scanned = MoonlightHost(
            name: "Apollo",
            address: "192.0.2.80",
            uniqueId: "",
            manual: false,
            vendor: .apollo,
            macAddress: "11:22:33:44:55:66"
        )
        let info = MoonlightServerInfo(
            hostname: "Apollo",
            uniqueId: "apollo-uuid-80",
            pairStatus: 0,
            currentGame: 0,
            state: "SUNSHINE_SERVER_FREE",
            mac: "11:22:33:44:55:66",
            localIp: "192.0.2.80",
            vendor: .apollo
        )
        let resolved = ManualAddressDeduplication.resolveMoonlightHost(
            typedAddress: "apollo.local",
            httpPort: MoonlightProtocol.httpPort,
            httpsPort: MoonlightProtocol.httpsPort,
            info: info,
            remembered: [],
            discovered: [scanned]
        )
        XCTAssertEqual(resolved.host.id, scanned.id, "typed hostname for scanned PC must reuse scanned host ID")
        XCTAssertEqual(resolved.host.address, "192.0.2.80")
        XCTAssertEqual(resolved.host.uniqueId, "apollo-uuid-80")

        // Merging into MoonlightConnectionManager keeps strictly one discovered host.
        let defaults = makeDefaults()
        let hostStore = MoonlightHostStore(defaults: defaults)
        let manager = MoonlightConnectionManager(
            store: hostStore,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        manager.mergeDiscovered(scanned)
        manager.mergeDiscovered(resolved.host)
        XCTAssertEqual(manager.discoveredHosts.count, 1)
        XCTAssertEqual(manager.discoveredHosts.first?.id, scanned.id)
    }

    func testManualMoonlightAddressMatchMigratesPerPcPreferencesAndNotifiesCoordinator() async {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let hostStore = MoonlightHostStore(defaults: defaults)
        let oldHost = MoonlightHost(name: "Apollo", address: "apollo.local", uniqueId: "apollo-uuid-90")
        hostStore.put(RememberedMoonlightHost(host: oldHost, paired: true))

        let gateway = ScriptedMoonlightGateway()
        let infoXml = "<root status_code=\"200\"><hostname>Apollo</hostname><uniqueid>apollo-uuid-90</uniqueid>"
            + "<PairStatus>1</PairStatus><currentgame>0</currentgame><state>SUNSHINE_SERVER_FREE</state></root>"
        gateway.answerPlain("/serverinfo", ScriptedMoonlightGateway.reply(infoXml))

        let moonlight = MoonlightConnectionManager(
            store: hostStore,
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let container = AppContainer(store: store, defaults: defaults, moonlight: moonlight, ticker: ManualTicker())
        defer { container.shutdown() }

        store.setMacAddress("AA:BB:CC:DD:EE:90", for: oldHost.id)
        store.setPcStreamOverride(StreamSettingsOverride(resolution: .r1440p), for: oldHost.id)
        store.setSwapCommandControl(true, for: oldHost.id)

        var migratedPairs: [(String, String)] = []
        let priorMigrate = container.coordinators.customConnection.onMigrateHost
        container.coordinators.customConnection.onMigrateHost = { from, to in
            migratedPairs.append((from, to))
            priorMigrate(from, to)
        }

        let outcome = await container.coordinators.customConnection.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "192.0.2.90", rawUdpPort: "")
        )
        XCTAssertEqual(outcome, .connectedOrUpdated)

        let newId = "moonlight:192.0.2.90"
        XCTAssertEqual(migratedPairs.count, 1)
        XCTAssertEqual(migratedPairs.first?.0, oldHost.id)
        XCTAssertEqual(migratedPairs.first?.1, newId)
        XCTAssertNil(store.macAddress(for: oldHost.id))
        XCTAssertEqual(store.macAddress(for: newId), "AA:BB:CC:DD:EE:90")
        XCTAssertEqual(store.pcStreamOverride(for: newId).resolution, .r1440p)
        XCTAssertTrue(store.swapCommandControl(for: newId))
    }
}

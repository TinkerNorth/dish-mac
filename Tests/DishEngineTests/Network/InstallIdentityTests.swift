// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// An install copied to another Mac becomes a device of its own there. On its
/// own Mac nothing ever touches its identity.
@MainActor
final class InstallIdentityTests: XCTestCase {

    private struct FakeMac: MacIdentifying {
        let uuid: String?

        func hardwareUUID() -> String? {
            uuid
        }
    }

    private struct Names: Equatable {
        let deviceId: String
        let uniqueId: String
    }

    private static let firstMac = "8F9A0C1E-51D2-4B6E-9A57-0D1F2E3A4B5C"
    private static let secondMac = "1B2C3D4E-6F70-4812-B3C4-D5E6F7089ABC"
    private static let key = String(repeating: "1f", count: 32)

    private let desk = DiscoveredServer(name: "Desk", ip: "10.0.0.5", machineId: "desk")
    private let couch = MoonlightHost(name: "Couch", address: "10.0.0.9")
    private var defaults: UserDefaults!
    private let keychain = InMemoryKeyStore()
    private var keychainHoldsMoonlight = false
    private var keychainKeeps: Set<String> = []

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
    }

    private func start(on uuid: String?) -> InstallIdentity.Standing {
        InstallIdentity(
            defaults: defaults,
            mac: FakeMac(uuid: uuid),
            pairingKeyIds: { [desk] in [desk.id] },
            removePairingKey: { [self] id in !keychainKeeps.contains("pairing keys") && keychain.removePairingKey(for: id) },
            removeMoonlightIdentity: { [self] in
                guard !keychainKeeps.contains("moonlight") else { return false }
                keychainHoldsMoonlight = false
                return true
            }
        ).settle()
    }

    private var store: ConnectionStore {
        ConnectionStore(defaults: defaults, keyStore: keychain)
    }

    private var hosts: MoonlightHostStore {
        MoonlightHostStore(defaults: defaults)
    }

    private var names: Names {
        Names(deviceId: store.getOrCreateDeviceId(), uniqueId: hosts.uniqueId())
    }

    /// An install in use: a paired PC with its pin and its screen, and a paired Moonlight host.
    private func pairBothHosts() {
        store.remember(desk)
        store.setSharedKey(Self.key, for: desk.id)
        store.setCertPin(host: desk.ip, fingerprintHex: "aa11")
        store.markScreenGranted(for: desk.id)
        hosts.put(RememberedMoonlightHost(host: couch, paired: true))
        keychainHoldsMoonlight = true
    }

    func testAnUpdateRecordsTheMacAndKeepsEveryPairing() {
        pairBothHosts()
        let before = names
        for _ in 1 ... 3 {
            XCTAssertEqual(start(on: Self.firstMac), .own)
            XCTAssertEqual(names, before, "the same device at every start")
        }
        XCTAssertEqual(store.sharedKey(for: desk.id), Self.key)
        XCTAssertEqual(hosts.host(id: couch.id)?.paired, true)
        XCTAssertTrue(keychainHoldsMoonlight)
        XCTAssertEqual(defaults.string(forKey: "install_mac")?.count, 64)
        XCTAssertFalse("\(defaults.dictionaryRepresentation())".contains(Self.firstMac), "the UUID itself is never stored")
    }

    func testACopyOnAnotherMacIsANewDeviceThatStillKnowsItsPcs() {
        pairBothHosts()
        let first = names
        XCTAssertEqual(start(on: Self.firstMac), .own)
        defaults.set(false, forKey: "wifi_legacy_migrated_v1")
        defaults.set(Self.key, forKey: "wifi_shared_key:mid:attic")

        XCTAssertEqual(start(on: Self.secondMac), .own)
        let second = names
        XCTAssertNotEqual(second.deviceId, first.deviceId)
        XCTAssertNotEqual(second.uniqueId, first.uniqueId)
        XCTAssertNil(store.sharedKey(for: desk.id))
        XCTAssertNil(store.sharedKey(for: "mid:attic"), "a key an old build left in preferences does not come back")
        XCTAssertFalse(keychainHoldsMoonlight)
        XCTAssertNil(store.screenGrant(for: desk.id), "the PC granted it to the first Mac")
        XCTAssertEqual(store.remembered().map(\.name), ["Desk"])
        XCTAssertEqual(store.remembered().map(\.ip), [desk.ip])
        XCTAssertEqual(store.certPin(host: desk.ip), "aa11")
        XCTAssertEqual(hosts.host(id: couch.id), RememberedMoonlightHost(host: couch, paired: false))

        keychainHoldsMoonlight = true
        XCTAssertEqual(start(on: Self.secondMac), .own)
        XCTAssertEqual(names, second, "and it stays that device")
        XCTAssertTrue(keychainHoldsMoonlight, "with the certificate it made there")
    }

    func testAMacThatDoesNotSayWhichItIsChangesNothing() {
        pairBothHosts()
        let before = names
        XCTAssertEqual(start(on: nil), .own)
        XCTAssertNil(defaults.string(forKey: "install_mac"))
        XCTAssertEqual(start(on: Self.firstMac), .own)
        let recorded = defaults.string(forKey: "install_mac")
        XCTAssertEqual(start(on: nil), .own)
        XCTAssertEqual(defaults.string(forKey: "install_mac"), recorded)
        XCTAssertEqual(names, before)
        XCTAssertEqual(store.sharedKey(for: desk.id), Self.key)
        XCTAssertTrue(keychainHoldsMoonlight)
    }

    func testWhatTheKeychainKeepsIsTriedAgainAtTheNextStart() {
        for kept in ["pairing keys", "moonlight"] {
            defaults = makeDefaults()
            pairBothHosts()
            let first = names
            _ = start(on: Self.firstMac)
            keychainKeeps = [kept]
            XCTAssertEqual(start(on: Self.secondMac), .mixed, kept)
            XCTAssertNotEqual(names.deviceId, first.deviceId, "never the first Mac's name, not even until the next start")
            keychainKeeps = []
            XCTAssertEqual(start(on: Self.secondMac), .own, kept)
            XCTAssertNil(store.sharedKey(for: desk.id))
            XCTAssertFalse(keychainHoldsMoonlight)
            let second = names
            XCTAssertEqual(start(on: Self.secondMac), .own, kept)
            XCTAssertEqual(names, second, "settled: \(kept)")
        }
    }

    /// A start cut short anywhere leaves the names gone or the first Mac still recorded, never the first Mac's names under the second.
    func testTheNamesGoFirstAndTheNewMacIsRecordedLast() {
        pairBothHosts()
        _ = names
        _ = start(on: Self.firstMac)
        let firstMac = defaults.string(forKey: "install_mac")
        var steps: [String] = []
        let note: (String) -> Bool = { [defaults] step in
            XCTAssertNil(defaults?.string(forKey: "deviceId"), step)
            XCTAssertNil(defaults?.string(forKey: "moonlight_uniqueid"), step)
            XCTAssertEqual(defaults?.string(forKey: "install_mac"), firstMac, step)
            steps.append(step)
            return true
        }
        let standing = InstallIdentity(
            defaults: defaults,
            mac: FakeMac(uuid: Self.secondMac),
            pairingKeyIds: { ["desk"] },
            removePairingKey: note,
            removeMoonlightIdentity: { note("moonlight") }
        ).settle()
        XCTAssertEqual(standing, .own)
        XCTAssertEqual(steps, ["desk", "moonlight"])
        XCTAssertNotEqual(defaults.string(forKey: "install_mac"), firstMac)
    }

    /// Each question may wait for the user to answer macOS, before there is a window to see.
    func testTheFirstRefusalEndsTheQuestionsOfAStart() {
        _ = start(on: Self.firstMac)
        let cases = [
            ("the list", ["the list"]),
            ("b", ["the list", "a", "b"]),
            ("moonlight", ["the list", "a", "b", "c", "moonlight"])
        ]
        for (refused, questions) in cases {
            var asked: [String] = []
            let ask: (String) -> Bool = { question in
                asked.append(question)
                return question != refused
            }
            let standing = InstallIdentity(
                defaults: defaults,
                mac: FakeMac(uuid: Self.secondMac),
                pairingKeyIds: { ask("the list") ? ["a", "b", "c"] : nil },
                removePairingKey: ask,
                removeMoonlightIdentity: { ask("moonlight") }
            ).settle()
            XCTAssertEqual(standing, .mixed, refused)
            XCTAssertEqual(asked, questions)
        }
    }

    /// Through the app's own start: with the keys gone, nothing in the list goes on saying "paired", and no
    /// PC is said to have forgotten a Mac it never met.
    func testAfterTheCopyStartsEveryPcIsFoundAndCanBePaired() async {
        pairBothHosts()
        store.noteRefusal(of: desk.id)
        store.onboarding.markLocalNetworkPrimed()
        _ = start(on: Self.firstMac)
        _ = start(on: Self.secondMac)
        let container = AppContainer(
            store: store,
            defaults: defaults,
            moonlight: MoonlightConnectionManager(
                store: hosts,
                gateway: ScriptedMoonlightGateway(),
                identity: nil,
                edges: FakeMoonlightEdges()
            ),
            ticker: ManualTicker()
        )
        container.runtime.wifi.http = HTTPClient(transport: StubHTTPTransport { StubHTTPTransport.json(200, "{}", for: $0) })
        container.runtime.moonlight.mergeDiscovered(couch)
        let unpaired = expectation(description: "both PCs are there, and neither is paired")
        let watch = container.hub.connectionsPublisher
            .first { $0.count == 2 && $0.allSatisfy { $0.live == .found && $0.record == .unpaired } }
            .sink { _ in unpaired.fulfill() }
        await fulfillment(of: [unpaired], timeout: 5)
        watch.cancel()
        container.shutdown()
    }

    func testMixedStandingBlocksSatellitePairingKeyReadsInConnectionStore() {
        pairBothHosts()
        _ = start(on: Self.firstMac)
        keychainKeeps = ["pairing keys"]
        let standing = start(on: Self.secondMac)
        XCTAssertEqual(standing, .mixed)

        // The underlying keychain still holds the copied Mac's key,
        // but ConnectionStore wired through effectiveKeyStore must hide it during `.mixed`.
        XCTAssertEqual(keychain.pairingKeyHex(for: desk.id), Self.key)
        let effective = InstallIdentity.effectiveKeyStore(standing: standing, backing: keychain)
        let guardedStore = ConnectionStore(defaults: defaults, keyStore: effective)
        XCTAssertNil(guardedStore.sharedKey(for: desk.id), ".mixed standing must not present kept Satellite pairing keys")
        XCTAssertEqual(guardedStore.certPin(host: desk.ip), "aa11", "host cert pin remains intact")
    }
}

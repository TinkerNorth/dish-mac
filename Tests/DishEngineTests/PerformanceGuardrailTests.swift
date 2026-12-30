// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import CryptoKit
import DishKernelProbes
import Foundation
import XCTest
@testable import DishCore
@testable import DishEngine

/// Deterministic performance and idle-power guardrails covering:
/// 1. Write-through caches for `CertPinVault`, `ConnectionStore.remembered()`,
///    and `BindingMemoryStore` (zero Keychain IPC / JSON decode on 1 Hz ticks).
/// 2. Decoupled `HostTelemetryStore` (zero structural `ConnectionSummary`
///    emissions on 1 Hz RTT jitter).
/// 3. Sub-50 ms wake-pipe teardown of `SatelliteClient.closeSocket()`.
/// 4. Lock-free `PadAudioTable` snapshot dispatch.
/// 5. Steady-state buffer reuse in `OpusEncoder` / `OpusDecoder`.
/// 6. Window-minimization pause (`didMiniaturize` / `didDeminiaturize`).
/// 7. One-time legacy migration sentinel, lazy device name fallback, and
///    idle-gated `WakePipeline` / `ControllerActivitySource`.
@MainActor
final class PerformanceGuardrailTests: XCTestCase {

    private var defaultsName: String!
    private var defaults: UserDefaults!
    private var bag = Set<AnyCancellable>()

    override func setUp() async throws {
        try await super.setUp()
        defaultsName = "dish.perf.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
    }

    override func tearDown() async throws {
        bag.removeAll()
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    // MARK: - 1. Write-through caches (zero Keychain IPC / JSON decode on steady-state reads)

    func testCertPinVaultCachesHitsAndMissesAndWritesThrough() {
        let keyStore = CountingKeyStore()
        keyStore.setCertPin("aa11", for: "10.0.0.1")
        let vault = ConnectionStore.CertPinVault(keyStore: keyStore)

        XCTAssertEqual(vault.certPin(host: "10.0.0.1"), "aa11")
        XCTAssertNil(vault.certPin(host: "10.0.0.2"))
        XCTAssertEqual(keyStore.certPinReads, 2, "cold lookup reads backing store once per host")

        for _ in 0 ..< 20 {
            XCTAssertEqual(vault.certPin(host: "10.0.0.1"), "aa11")
            XCTAssertNil(vault.certPin(host: "10.0.0.2"))
        }
        XCTAssertEqual(keyStore.certPinReads, 2, "warm hit and miss lookups execute zero Keychain IPCs")

        vault.setCertPin(host: "10.0.0.2", fingerprintHex: "bb22")
        XCTAssertEqual(vault.certPin(host: "10.0.0.2"), "bb22")
        XCTAssertEqual(keyStore.certPinReads, 2, "setCertPin writes through to cache")

        vault.forgetCertPin(host: "10.0.0.1")
        XCTAssertNil(vault.certPin(host: "10.0.0.1"))
        XCTAssertEqual(keyStore.certPinReads, 2, "forgetCertPin updates cache to absent")
    }

    func testConnectionStoreCachesRememberedAndBindingsWithoutRedecoding() {
        let keyStore = CountingKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)
        let server = DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den")
        store.remember(server)
        store.bindingMemory.remember(
            RememberedSatelliteBinding(slotId: "pad-1", satelliteId: server.id, emulatedType: 2)
        )

        // Prime both caches, then corrupt raw UserDefaults blobs out-of-band:
        // cache hits must serve the in-memory snapshot rather than re-decoding.
        XCTAssertEqual(store.remembered().map(\.id), [server.id])
        XCTAssertEqual(store.bindingMemory.bindings().count, 1)

        defaults.set(Data("not-json".utf8), forKey: "wifi_list")
        defaults.set(Data("not-json".utf8), forKey: BindingMemoryStore.bindingsKey)

        XCTAssertEqual(store.remembered().map(\.id), [server.id], "remembered() served from write-through cache")
        XCTAssertEqual(store.bindingMemory.bindings().first?.satelliteId, server.id, "bindings() served from write-through cache")
    }

    func testCertPinVaultDoesNotNegativeCacheTransientKeychainError() {
        let keyStore = CountingKeyStore()
        keyStore.simulateTransientPinError = true
        let vault = ConnectionStore.CertPinVault(keyStore: keyStore)

        XCTAssertNil(vault.certPin(host: "10.0.0.9"))
        XCTAssertEqual(keyStore.certPinReads, 1)

        // Once the Keychain unlocks, the transient failure must not have poisoned the cache.
        keyStore.simulateTransientPinError = false
        keyStore.setCertPin("ff00", for: "10.0.0.9")
        XCTAssertEqual(vault.certPin(host: "10.0.0.9"), "ff00")
        XCTAssertEqual(keyStore.certPinReads, 2)
    }

    func testLegacyKeyMigrationSentinelSkipsRedundantScans() {
        let keyStore = CountingKeyStore()
        defaults.set("deadbeef", forKey: "wifi_shared_key:mid:first")
        _ = ConnectionStore(defaults: defaults, keyStore: keyStore)
        XCTAssertEqual(keyStore.pairingKeyHex(for: "mid:first"), "deadbeef")
        XCTAssertNil(defaults.string(forKey: "wifi_shared_key:mid:first"))

        // Once the sentinel is set, subsequent launches skip dictionaryRepresentation() scanning.
        defaults.set("cafebabe", forKey: "wifi_shared_key:mid:late")
        _ = ConnectionStore(defaults: defaults, keyStore: keyStore)
        XCTAssertEqual(
            defaults.string(forKey: "wifi_shared_key:mid:late"),
            "cafebabe",
            "sentinel flag prevents scanning UserDefaults.dictionaryRepresentation() on every launch"
        )
    }

    // MARK: - 2. Decoupled 1 Hz RTT telemetry (zero structural hub/summary invalidations)

    func testOneHzLatencyTicksTriggerZeroStructuralEmissionsAndZeroKeychainReads() {
        let keyStore = CountingKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)
        let server = DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den")
        store.remember(server)
        store.setCertPin(host: server.ip, fingerprintHex: "aabbcc")

        let (wifi, hub) = makeQuietHub(store: store)
        let conn = WifiConnection(id: server.id, server: server)
        let client = SatelliteClient()
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: 9,
            token: 1,
            sessionKey: SymmetricKey(data: Data(repeating: 7, count: 32))
        ))
        conn.markConnecting()
        conn.markConnected(client: client, connectionId: "sess-1", epoch: 1, hooks: SessionHooks())
        defer { conn.markDisconnected() }
        wifi.register(conn)
        hub.rebuild()

        keyStore.resetCounters()
        var structuralEmissions = 0
        var telemetryEmissions = 0
        hub.connectionsPublisher.dropFirst().sink { _ in structuralEmissions += 1 }.store(in: &bag)
        hub.hostTelemetry.statePublisher.dropFirst().sink { _ in telemetryEmissions += 1 }.store(in: &bag)

        for tick in 1 ... 10 {
            conn.publishLatencySample(p50OneWayMs: Double(tick) + 0.25, samples: tick)
        }

        XCTAssertEqual(structuralEmissions, 0, "1 Hz RTT ticks must never invalidate structural connections or MenuBar/AudioPipeline")
        XCTAssertEqual(keyStore.certPinReads, 0, "1 Hz RTT ticks must execute zero Keychain reads")
        XCTAssertGreaterThanOrEqual(telemetryEmissions, 1)
        XCTAssertEqual(hub.hostTelemetry.state[server.id]?.latencyMs, 10.3)
    }

    private func makeQuietHub(store: ConnectionStore) -> (WifiConnectionManager, ConnectionHub) {
        let emptyDiscovery = WifiConnectionManager.DiscoveryPaths {
            WifiConnectionManager.ScanResult(broadcast: [], mdns: [], localNetworkDenied: false)
        }
        let wifi = WifiConnectionManager(store: store, discovery: emptyDiscovery)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        return (wifi, ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ManualTicker()))
    }

    // MARK: - 3. Sub-50 ms wake-pipe socket teardown

    func testSatelliteClientCloseSocketWakesPollImmediately() {
        let client = SatelliteClient()
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: 9,
            token: 1,
            sessionKey: SymmetricKey(data: Data(repeating: 0x11, count: 32))
        ))
        client.startReceiveLoop()
        // Allow the background receive thread to enter Darwin.poll().
        Thread.sleep(forTimeInterval: 0.02)

        let start = DispatchTime.now().uptimeNanoseconds
        client.closeSocket()
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

        XCTAssertLessThan(
            elapsedMs,
            50.0,
            "closeSocket() must wake Darwin.poll() immediately via wake pipe instead of waiting 500 ms SO_RCVTIMEO"
        )
    }

    // MARK: - 4. Lock-free PadAudioTable snapshot dispatch

    func testPadAudioTablePublishesImmutableSnapshotForReceiveDispatch() {
        let table = PadAudioTable()
        var paths = ReturnPathHandlers(audio: table)
        let speakerCount = AtomicInt(0)
        let hapticCount = AtomicInt(0)
        let ledCount = AtomicInt(0)

        let snapshot = table.set(
            PadAudioHandlers(
                speaker: { _ in _ = speakerCount.incrementAndGet() },
                haptic: { _ in _ = hapticCount.incrementAndGet() },
                micLed: { _ in _ = ledCount.incrementAndGet() }
            ),
            for: 2
        )
        paths.apply(audio: snapshot)

        let frame = AudioFrame(controllerIndex: 2, seq: 1, opus: Data([1, 2, 3]))
        paths.speakerAudio?(frame)
        paths.hapticAudio?(frame)
        paths.micLed?(MicLedCommand(controllerIndex: 2, state: .on))

        XCTAssertEqual(speakerCount.get(), 1)
        XCTAssertEqual(hapticCount.get(), 1)
        XCTAssertEqual(ledCount.get(), 1)

        // Removing slot 2 publishes a fresh snapshot that ignores further frames.
        paths.apply(audio: table.set(nil, for: 2))
        paths.speakerAudio?(frame)
        XCTAssertEqual(speakerCount.get(), 1)
    }

    // MARK: - 5. OpusCodec steady-state buffer reuse

    func testOpusEncoderAndDecoderReuseScratchBuffersAcrossConsecutiveFrames() throws {
        let encoder = try XCTUnwrap(OpusEncoder(channels: 1, bitrate: 32000))
        let decoder = try XCTUnwrap(OpusDecoder(channels: 1))
        let samples = (0 ..< AudioWire.samplesPerChannel).map { index in
            Float(sin(2.0 * Double.pi * 440.0 * Double(index) / Double(AudioWire.sampleRate))) * 0.5
        }

        var nonZeroEnergyFrames = 0
        for _ in 0 ..< 40 {
            let packet = try XCTUnwrap(encoder.encode(samples), "encoder must produce an Opus packet")
            XCTAssertFalse(packet.isEmpty)
            var decodedCount = 0
            var energy: Float = 0
            decoder.decode(packet) { buffer in
                decodedCount = buffer.count
                for sample in buffer {
                    energy += abs(sample)
                }
            }
            XCTAssertEqual(decodedCount, AudioWire.samplesPerChannel)
            if energy > 1.0 {
                nonZeroEnergyFrames += 1
            }
        }
        XCTAssertGreaterThan(nonZeroEnergyFrames, 20, "reused Opus buffers must decode valid audio across consecutive frames")

        // Concealed (nil) packet returns silence of exact frame width.
        var silencePeak: Float = 0
        decoder.decode(nil) { buffer in
            XCTAssertEqual(buffer.count, AudioWire.samplesPerChannel)
            silencePeak = buffer.reduce(0) { max($0, abs($1)) }
        }
        XCTAssertEqual(silencePeak, 0)
    }

    // MARK: - 6. Window minimization pauses animations and background discovery

    func testWindowMinimizationPausesAnimationsAndForegroundDiscovery() {
        let didMiniaturize = PassthroughSubject<Void, Never>()
        let didDeminiaturize = PassthroughSubject<Void, Never>()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let emptyDiscovery = WifiConnectionManager.DiscoveryPaths {
            WifiConnectionManager.ScanResult(broadcast: [], mdns: [], localNetworkDenied: false)
        }
        let model = AppContainer(
            store: store,
            lifecycle: LifecycleSignals(
                willSleep: Empty().eraseToAnyPublisher(),
                didWake: Empty().eraseToAnyPublisher(),
                didMiniaturize: didMiniaturize.eraseToAnyPublisher(),
                didDeminiaturize: didDeminiaturize.eraseToAnyPublisher()
            ),
            defaults: defaults,
            moonlight: moonlight,
            discovery: emptyDiscovery
        )
        model.pageAppeared(.home)
        model.windowAppeared()
        XCTAssertFalse(model.uiAnimationsPaused)

        didMiniaturize.send()
        XCTAssertTrue(model.uiAnimationsPaused, "minimizing the window must pause DishLoaders animations and telemetry")

        didDeminiaturize.send()
        XCTAssertFalse(model.uiAnimationsPaused, "restoring the window must resume animations and telemetry")

        model.windowDisappeared()
        XCTAssertTrue(model.uiAnimationsPaused, "closing the window must pause UI animations")

        // Close-while-minimized -> reopen must clear windowMiniaturized and resume animations.
        model.windowAppeared()
        didMiniaturize.send()
        XCTAssertTrue(model.uiAnimationsPaused)
        model.windowDisappeared()
        model.windowAppeared()
        XCTAssertFalse(model.uiAnimationsPaused, "reopening a window closed while minimized must resume UI animations")
    }

    func testHostTelemetryStoreSkipsRefreshWhilePausedAndResubscribesOnReplacement() {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let server = DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den")
        store.remember(server)
        let (wifi, hub) = makeQuietHub(store: store)

        let first = makeConnectedSatellite(server: server, token: 1, connectionId: "s1")
        defer { first.markDisconnected() }
        wifi.register(first)

        hub.hostTelemetry.setPaused(true)
        first.publishLatencySample(p50OneWayMs: 4.5, samples: 1)
        XCTAssertNil(hub.hostTelemetry.state[server.id]?.latencyMs, "paused telemetry store skips 1 Hz Satellite refresh")

        hub.hostTelemetry.setPaused(false)
        XCTAssertEqual(hub.hostTelemetry.state[server.id]?.latencyMs, 4.5, "unpausing refreshes immediately")

        // Replace connection object under the exact same ID and verify live subscription rebinds.
        let replacement = makeConnectedSatellite(server: server, token: 2, connectionId: "s2")
        defer { replacement.markDisconnected() }
        wifi.register(replacement)

        replacement.publishLatencySample(p50OneWayMs: 9.2, samples: 1)
        XCTAssertEqual(hub.hostTelemetry.state[server.id]?.latencyMs, 9.2, "replaced WifiConnection must re-subscribe cleanly")
    }

    private func makeConnectedSatellite(server: DiscoveredServer, token: UInt32, connectionId: String) -> WifiConnection {
        let conn = WifiConnection(id: server.id, server: server)
        let client = SatelliteClient()
        let key = SymmetricKey(data: Data(repeating: UInt8(truncatingIfNeeded: token), count: 32))
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: 9, token: token, sessionKey: key))
        conn.markConnecting()
        conn.markConnected(client: client, connectionId: connectionId, epoch: Int(token), hooks: SessionHooks())
        return conn
    }

    // MARK: - 7. Startup & idle wakeup guards

    func testDevicePreferenceStoreUsesPersistedNameWithoutFallback() {
        defaults.set("Studio Mac", forKey: DevicePreferenceStore.deviceNameKey)
        let store = DevicePreferenceStore(defaults: defaults)
        XCTAssertEqual(store.state, "Studio Mac")
    }

    func testWakePipelineKeepsActivityTimerStoppedWhenIdle() {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let emptyDiscovery = WifiConnectionManager.DiscoveryPaths {
            WifiConnectionManager.ScanResult(broadcast: [], mdns: [], localNetworkDenied: false)
        }
        let wifi = WifiConnectionManager(store: store, discovery: emptyDiscovery)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let ticker = ManualTicker()
        let hub = ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ticker)
        let processor = GamepadInputProcessor()
        let keepAwake = KeepAwakePreferenceStore(defaults: defaults)
        let pipeline = WakePipeline(hub: hub, processor: processor, keepAwake: keepAwake, inhibitor: NoopWakeInhibitor(), ticker: ticker)

        pipeline.start()
        XCTAssertEqual(ticker.activeCount, 0)
        XCTAssertEqual(pipeline.streamingCount.state, 0)
        XCTAssertFalse(pipeline.activity.isTicking, "activity timer must not be armed when streamingCount == 0")
        XCTAssertFalse(pipeline.activity.state, "activity source must stay idle when streamingCount == 0")
    }

    func testBundledControllerDbSinglePassLaunchLoadsOnlyRequestedLocales() throws {
        let loaded = try XCTUnwrap(BundledControllerDb.loadForLaunch(locales: ["de"]))
        XCTAssertGreaterThan(loaded.manifest.dbVersion, 0)
        XCTAssertFalse(loaded.database.records.isEmpty)
        XCTAssertEqual(Set(loaded.strings.tables.keys).subtracting(["en", "de"]), [])
    }
}

private final class NoopWakeInhibitor: WakeInhibitor {
    private(set) var held: KeepAwakeReach = .none
    func hold(_ reach: KeepAwakeReach, reason _: String) {
        held = reach
    }

    func release() {
        held = .none
    }
}

private final class CountingKeyStore: KeyStore, Sendable {
    private struct Storage {
        var pairingKeys: [String: String] = [:]
        var certPins: [String: String] = [:]
        var certPinReads = 0
        var simulateTransientPinError = false
    }

    private let box = TestLockedBox(Storage(), name: "keystore.counting")

    var certPinReads: Int {
        box.get().certPinReads
    }

    var simulateTransientPinError: Bool {
        get { box.get().simulateTransientPinError }
        set { box.mutate { $0.simulateTransientPinError = newValue } }
    }

    func resetCounters() {
        box.mutate { $0.certPinReads = 0 }
    }

    func pairingKeyHex(for id: String) -> String? {
        box.get().pairingKeys[id]
    }

    @discardableResult
    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        box.mutate { $0.pairingKeys[id] = keyHex }
        return true
    }

    func removePairingKey(for id: String) {
        box.mutate { _ = $0.pairingKeys.removeValue(forKey: id) }
    }

    func certPin(for host: String) -> String? {
        certPinResult(for: host).value
    }

    func certPinResult(for host: String) -> KeyStoreReadResult {
        box.mutate { storage in
            storage.certPinReads += 1
            if storage.simulateTransientPinError {
                return .transientError
            }
            return storage.certPins[host].map(KeyStoreReadResult.found) ?? .notFound
        }
    }

    @discardableResult
    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool {
        box.mutate { storage in
            if fingerprintHex.isEmpty {
                storage.certPins.removeValue(forKey: host)
            } else {
                storage.certPins[host] = fingerprintHex
            }
        }
        return true
    }

    func removeCertPin(for host: String) {
        box.mutate { _ = $0.certPins.removeValue(forKey: host) }
    }
}

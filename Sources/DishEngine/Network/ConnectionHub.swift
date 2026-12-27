// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation
import Observation

/// Aggregates the satellite pool and the Moonlight hosts into the flat
/// `[ConnectionSummary]` the UI consumes, and owns the slot → connection
/// binding table and its memory across restarts. Mirrors `ConnectionHub.kt`
/// less its Bluetooth rows, which are Android's own. A satellite and a
/// Moonlight host each carry up to four pads, so binding another slot evicts
/// nothing; a fifth is refused at a satellite, and what the bindings ask of
/// each host is converged by the app.
@MainActor
@Observable
final class ConnectionHub {

    private(set) var connections: [ConnectionSummary] = [] {
        didSet { connectionsSubject.send(connections) }
    }

    private(set) var discoveredConnections: [ConnectionSummary] = [] {
        didSet { discoveredConnectionsSubject.send(discoveredConnections) }
    }

    /// slotId -> connectionId
    var bindings: [String: String] = [:] {
        didSet { bindingsSubject.send(bindings) }
    }

    @ObservationIgnored private let connectionsSubject = CurrentValueSubject<[ConnectionSummary], Never>([])
    @ObservationIgnored private let discoveredConnectionsSubject = CurrentValueSubject<[ConnectionSummary], Never>([])
    @ObservationIgnored private let bindingsSubject = CurrentValueSubject<[String: String], Never>([:])

    var connectionsPublisher: AnyPublisher<[ConnectionSummary], Never> {
        connectionsSubject.eraseToAnyPublisher()
    }

    var discoveredConnectionsPublisher: AnyPublisher<[ConnectionSummary], Never> {
        discoveredConnectionsSubject.eraseToAnyPublisher()
    }

    var bindingsPublisher: AnyPublisher<[String: String], Never> {
        bindingsSubject.eraseToAnyPublisher()
    }

    /// The Moonlight facts as last emitted: `@Published` delivers before the
    /// write lands, so the rows read these mirrors, never the properties.
    struct MoonlightRowFacts {
        var pool: [String: MoonlightConnection] = [:]
        var remembered: [RememberedMoonlightHost] = []
        var discovered: [MoonlightHost] = []
        var discoveredIds: Set<String> = []
        var verifiedIds: Set<String> = []
    }

    let wifi: WifiConnectionManager
    let store: ConnectionStore
    let moonlight: MoonlightConnectionManager?
    /// The satellite bindings kept across restarts; a Moonlight host's live
    /// in its manager's store.
    let memory: BindingMemoryStore
    /// High-frequency per-host telemetry (`latencyMs`, `retryInSeconds`)
    /// decoupled from structural `connections` rebuilds.
    let hostTelemetry: HostTelemetryStore
    /// The pads whose standing binding was already tried while they stay
    /// attached, so a refused one is not retried by every emission.
    var restoreTried: Set<String> = []
    private var cancellables = Set<AnyCancellable>()
    private var perConnCancellables: [String: AnyCancellable] = [:]
    private var perHostCancellables: [String: AnyCancellable] = [:]
    var hosts = MoonlightRowFacts()

    init(wifi: WifiConnectionManager, store: ConnectionStore, moonlight: MoonlightConnectionManager? = nil) {
        self.wifi = wifi
        self.store = store
        self.moonlight = moonlight
        memory = store.bindingMemory
        hostTelemetry = HostTelemetryStore(wifi: wifi, moonlight: moonlight)

        // Rebuild summaries whenever the connection pool changes or any
        // individual connection's state changes.
        wifi.connectionsPublisher
            .sink { [weak self] pool in self?.subscribeToPool(pool) }
            .store(in: &cancellables)

        // Discovery changes also flip `.ready` ⇄ `.saved` (paired-seen vs
        // paired-not-seen), so rebuild on every discovery emission. Mirrors
        // dish-android's `combine(..., satellite.discoveredServers, ...)`.
        wifi.discoveredServersPublisher
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)

        // The persistent "Needs pairing" set drives the `.stale` row chip;
        // mutate-on-failed-silent-retry / clear-on-live-session changes
        // happen on the manager and must trigger a summary rebuild. Mirrors
        // dish-android's `combine(..., staleSatelliteIds, ...)`.
        wifi.staleSatelliteIdsPublisher
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)

        // Low-frequency structural backoff start/stop transitions flip
        // `ConnectionSummary.isRetrying` (P11) without 1 Hz rebuilds.
        wifi.retryChanged
            .sink { [weak self] in self?.rebuild() }
            .store(in: &cancellables)

        // Roll back local bindings when the server rejects a controller add;
        // the memory stays, tried again when the pad next attaches.
        wifi.slotRegistrationFailed
            .sink { [weak self] slotId in self?.release(slotId: slotId) }
            .store(in: &cancellables)

        if let moonlight {
            observeMoonlight(moonlight)
        }
    }

    /// The hosts' rows follow the pool (and each connection's phase and
    /// pads), the records, the scan and the proofs of pairing.
    private func observeMoonlight(_ moonlight: MoonlightConnectionManager) {
        moonlight.connectionsPublisher
            .sink { [weak self] pool in self?.subscribeToHosts(pool) }
            .store(in: &cancellables)
        moonlight.rememberedHostsPublisher
            .sink { [weak self] remembered in
                self?.hosts.remembered = remembered
                self?.rebuild()
            }
            .store(in: &cancellables)
        moonlight.discoveredHostsPublisher
            .sink { [weak self] discovered in
                self?.hosts.discovered = discovered
                self?.hosts.discoveredIds = Set(discovered.map(\.id))
                self?.rebuild()
            }
            .store(in: &cancellables)
        moonlight.verifiedHostIdsPublisher
            .sink { [weak self] verified in
                self?.hosts.verifiedIds = verified
                self?.rebuild()
            }
            .store(in: &cancellables)
    }

    private func subscribeToPool(_ pool: [String: WifiConnection]) {
        // Drop subscriptions for removed entries.
        for (id, _) in perConnCancellables where pool[id] == nil {
            perConnCancellables.removeValue(forKey: id)
        }
        // Add subscriptions for new entries.
        for (id, conn) in pool where perConnCancellables[id] == nil {
            let cancellable = conn.changed
                .sink { [weak self] _ in self?.rebuild() }
            perConnCancellables[id] = cancellable
        }
        rebuild(pool: pool)
    }

    private func subscribeToHosts(_ pool: [String: MoonlightConnection]) {
        for (id, _) in perHostCancellables where pool[id] == nil {
            perHostCancellables.removeValue(forKey: id)
        }
        for (id, conn) in pool where perHostCancellables[id] == nil {
            perHostCancellables[id] = conn.changed
                .sink { [weak self] _ in self?.rebuild() }
        }
        hosts.pool = pool
        rebuild()
    }

    /// Derives `LinkState` from the wire-level `SessionState`, the persistent
    /// `staleSatelliteIds` set, and whether `id` is currently in the
    /// discovery set:
    /// - `.live`      → `.connected`
    /// - `.linking`   → `.connecting`
    /// - `.faltering` → `.unstable`
    /// - `SessionState.stale` → `.unstable` while the silent re-handshake is
    ///   in flight — the row stays on the live-ish chip rather than flicking
    ///   back to `.saved` between the heartbeat drop and the retry landing.
    /// - `.idle` / no session:
    ///     id in staleSatelliteIds → `.stale` ("Needs pairing"), so the row
    ///       still tells the user that the next tap will prompt for a PIN
    ///       rather than silently retrying the same broken handshake. This
    ///       is the persistent counterpart to `SessionState.stale`'s
    ///       transient one — it survives the `disconnect`+silent-retry tear
    ///       down/rebuild cycle by living on `WifiConnectionManager` rather
    ///       than the per-connection state machine.
    ///     in discoveredIds        → `.ready`
    ///     not in discoveredIds    → `.saved`
    ///
    /// Mirrors the Android `staleSatelliteIds` derivation in
    /// `SatelliteConnectionManager.kt`.
    func rebuild(pool: [String: WifiConnection]? = nil) {
        PerfSignposts.withInterval("ConnectionHub.rebuild") {
            let pool = pool ?? wifi.connections
            let remembered = Dictionary(uniqueKeysWithValues: store.remembered().map { ($0.id, $0) })
            let discoveredIds = Set(wifi.discoveredServers.map(\.id))
            let staleIds = wifi.staleSatelliteIds
            // Only paired/remembered satellites (or an already-authenticated live session)
            // belong in `Paired`. An unpaired discovered PC whose connection is merely
            // pooled during pairing stays in `Found on network` until pairing completes.
            let livePoolIds = pool.compactMap { $0.value.hasLiveSession ? $0.key : nil }
            let ids = Set(remembered.keys).union(livePoolIds)
            let out: [ConnectionSummary] = ids.compactMap { id in
                let conn = pool[id]
                guard let server = conn?.server ?? remembered[id]?.toDiscovered() else { return nil }
                return satelliteSummary(id: id, server: server, conn: conn, discoveredIds: discoveredIds, staleIds: staleIds)
            }
            let nextConnections = Self.deduplicateSummaries(out + moonlightSummaries())
                .sorted { $0.recordName < $1.recordName }
            if connections != nextConnections {
                connections = nextConnections
            }
            let knownIds = Set(nextConnections.map(\.id))
            let nextDiscovered = buildDiscoveredSummaries(excluding: knownIds)
            if discoveredConnections != nextDiscovered {
                discoveredConnections = nextDiscovered
            }
        }
    }

    private func satelliteLinkState(
        _ id: String,
        conn: WifiConnection?,
        discoveredIds: Set<String>,
        staleIds: Set<String>
    ) -> LinkState {
        switch conn?.state {
        case .live: .connected
        case .linking: .connecting
        case .faltering, .stale: .unstable
        default: staleIds.contains(id) ? .stale : (discoveredIds.contains(id) ? .ready : .saved)
        }
    }

    private func satelliteSummary(
        id: String,
        server: DiscoveredServer,
        conn: WifiConnection?,
        discoveredIds: Set<String>,
        staleIds: Set<String>
    ) -> ConnectionSummary {
        let live = satelliteLinkState(id, conn: conn, discoveredIds: discoveredIds, staleIds: staleIds)
        let bound = satelliteSlotIds(id, conn: conn)
        let probe = wifi.capabilities[id]
        let capacity = conn?.maxControllers ?? probe?.maxControllers ?? ProtocolConstants.maxControllersPerConnection
        let backendUnavailable = conn?.hasLiveSession == true && conn?.backendUnavailable == true
        return ConnectionSummary(
            id: id,
            name: server.name,
            address: server.ip,
            udpPort: server.udpPort,
            live: live,
            boundSlotId: bound.first,
            compat: conn?.protocolCompat ?? .unknown,
            boundSlotIds: bound,
            maxControllers: capacity,
            otherSlots: conn?.otherSlots ?? 0,
            mouseControlGranted: conn?.mouseControlGranted ?? false,
            mouseControlDenyReason: conn?.mouseControlDenyReason,
            mouseControlSupported: probe?.host.mouseControl.supported ?? false,
            mouseControlAvailable: probe?.host.mouseControl.available ?? false,
            pointerRefused: conn?.pointerRefused ?? false,
            settledProtocolVersion: conn?.hasLiveSession == true ? (conn?.settledProtocolVersion ?? 0) : 0,
            serverVersion: probe?.serverVersion ?? "",
            hapticAudioAvailable: probe?.audioVerdict.hapticAudio ?? false,
            tofuFingerprint: store.certPin(host: server.ip),
            lastCloseReason: conn?.lastCloseReason,
            pcBusy: conn?.pcBusy ?? false,
            identityChanged: conn?.identityChanged ?? false,
            isRetrying: live == .connecting && wifi.isRetryScheduled(for: id),
            backendUnavailable: backendUnavailable,
            availableProtocols: [.satellite],
            macAddress: normalizeMacAddress(server.macAddress) ?? store.macAddress(for: id),
            preferredProtocol: store.preferredProtocol(for: id),
            sleepSupported: probe?.sleepSupported ?? false,
            sleepAllowed: probe?.sleepAllowed ?? false,
            keyboardControlGranted: conn?.keyboardControlGranted ?? false,
            clipboardGranted: conn?.clipboardGranted ?? false
        )
    }

    private func satelliteSlotIds(_ id: String, conn: WifiConnection?) -> [String] {
        let bound = bindings.filter { $0.value == id }.keys.sorted()
        let index = { (slotId: String) in conn?.controllerIndex(of: slotId) ?? ProtocolConstants.maxControllersPerConnection }
        return bound.sorted { index($0) < index($1) }
    }
}

// MARK: - Binding

extension ConnectionHub {

    /// Bind `slotId` to `connectionId`; false when a satellite already
    /// carries four pads. The slot's prior owner lets go, the satellite takes
    /// the pad on the lowest free index before the table publishes (so the
    /// hot path's route already knows it), and the binding is remembered.
    /// The pad's detected capabilities become a satellite descriptor's
    /// claims, and its family picks the catalog type it is emulated as; a
    /// Moonlight pad's arrival is composed by the app.
    @discardableResult
    func bind(slotId: String, connectionId: String, capabilities: ControllerCapabilities, family: PadFamily) -> Bool {
        let toHost = Self.isMoonlight(connectionId)
        guard toHost || satelliteHasRoom(connectionId, for: slotId) else { return false }
        if let priorConnection = bindings[slotId], priorConnection != connectionId {
            releaseSlot(slotId, from: priorConnection)
        }
        if !toHost {
            let type = wifi.resolveControllerType(for: connectionId, slotId: slotId, family: family)
            wifi.get(connectionId)?.attachSlot(slotId, controllerType: type, capabilities: capabilities, family: family)
        }
        var current = bindings
        current[slotId] = connectionId
        bindings = current
        rebuild()
        if toHost {
            moonlight?.userDisconnectedHostIds.remove(connectionId)
            moonlight?.rememberInterest(hostId: connectionId)
        }
        remember(slotId: slotId, connectionId: connectionId)
        return true
    }

    /// A satellite carries up to its dynamic `maxControllers` (up to 16); a slot
    /// it already carries rebinds in place.
    private func satelliteHasRoom(_ connectionId: String, for slotId: String) -> Bool {
        let others = bindings.filter { $0.value == connectionId && $0.key != slotId }.count
        let capacity = wifi.get(connectionId)?.maxControllers ?? ProtocolConstants.maxControllersPerConnection
        return others < capacity
    }

    /// The slot's connection lets go of it: a satellite detaches that pad
    /// alone, a Moonlight host's pad leaves on the next converge.
    private func releaseSlot(_ slotId: String, from connectionId: String) {
        wifi.get(connectionId)?.detachSlot(slotId)
        wifi.motionStatus.clear(SlotKey(connectionId: connectionId, slotId: slotId))
        wifi.applyAnswers.clear(SlotKey(connectionId: connectionId, slotId: slotId))
    }

    /// The user let the pad go: the binding and its memory both end.
    func unbind(slotId: String) {
        release(slotId: slotId)
        forgetMemory(slotId: slotId)
    }

    /// The pad left, or its satellite refused it: the binding ends and its
    /// memory stays, for the pad's return.
    func release(slotId: String) {
        guard let cid = bindings.removeValue(forKey: slotId) else { return }
        releaseSlot(slotId, from: cid)
        rebuild()
    }

    /// The pads attached now, from the emission itself: a binding whose pad
    /// left is released with its memory kept, and its standing binding is
    /// due again when the pad returns.
    func keepPresent(_ present: Set<String>) {
        restoreTried.formIntersection(present)
        for slotId in bindings.keys where !present.contains(slotId) {
            release(slotId: slotId)
        }
    }

    /// Forget: every pad bound to the connection lets go, and so does every
    /// binding remembered for it, whether or not its pad is here.
    func forgetBindings(of connectionId: String) {
        for (slotId, bound) in bindings where bound == connectionId {
            unbind(slotId: slotId)
        }
        memory.forgetSatellite(connectionId)
    }

    /// The user's Emulate pick for a bound slot; nil returns to the family's
    /// own type (a satellite) or the host's own pick (a Moonlight host). A
    /// live satellite binding re-sends that pad's descriptor with the new
    /// type; a Moonlight pad is re-announced by the app's converge.
    func setEmulatedType(slotId: String, type: Int?, family: PadFamily) {
        guard let connectionId = bindings[slotId] else { return }
        let key = SlotKey(connectionId: connectionId, slotId: slotId)
        if let type {
            wifi.typeOverrides.setType(type, for: key)
        } else {
            wifi.typeOverrides.clear(key)
        }
        remember(slotId: slotId, connectionId: connectionId)
        if Self.isMoonlight(connectionId) {
            return
        }
        let resolved = wifi.resolveControllerType(for: connectionId, slotId: slotId, family: family)
        wifi.get(connectionId)?.setControllerType(resolved, for: slotId)
    }

    /// The bound pad's claims changed; its descriptor follows while live.
    func setCapabilities(slotId: String, _ capabilities: ControllerCapabilities) {
        guard let connectionId = bindings[slotId] else { return }
        wifi.get(connectionId)?.setCapabilities(capabilities, for: slotId)
    }

    /// Migrates live and remembered bindings when a connection's stable ID changes
    /// (for example editing a Moonlight host's address or a legacy `wifi:` row).
    func updateBindingTarget(
        from oldConnectionId: String,
        to newConnectionId: String,
        slotMetadata: [String: (capabilities: ControllerCapabilities, family: PadFamily)] = [:]
    ) {
        guard oldConnectionId != newConnectionId else { return }
        wifi.typeOverrides.migrateConnection(from: oldConnectionId, to: newConnectionId)
        wifi.motionStatus.migrateConnection(from: oldConnectionId, to: newConnectionId)
        wifi.applyAnswers.migrateConnection(from: oldConnectionId, to: newConnectionId)
        wifi.clearStale(oldConnectionId)
        var updatedBindings = bindings
        var migratedLiveSlots: [String] = []
        for (slotId, cid) in bindings where cid == oldConnectionId {
            updatedBindings[slotId] = newConnectionId
            migratedLiveSlots.append(slotId)
            remember(slotId: slotId, connectionId: newConnectionId)
        }
        for standing in standingBindings() where standing.connectionId == oldConnectionId {
            if Self.isMoonlight(newConnectionId) {
                rememberOnHost(slotId: standing.slotId, hostId: newConnectionId, pick: standing.emulatedType)
            } else {
                rememberOnSatellite(slotId: standing.slotId, satelliteId: newConnectionId, pick: standing.emulatedType)
            }
        }
        if !Self.isMoonlight(newConnectionId), let newConn = wifi.get(newConnectionId) {
            for slotId in migratedLiveSlots.sorted() where newConn.controllerIndex(of: slotId) == nil {
                let meta = slotMetadata[slotId]
                let family = meta?.family ?? .other
                let caps = meta?.capabilities ?? .none
                let resolved = wifi.resolveControllerType(for: newConnectionId, slotId: slotId, family: family)
                newConn.attachSlot(slotId, controllerType: resolved, capabilities: caps, family: family)
            }
        }
        if !migratedLiveSlots.isEmpty {
            bindings = updatedBindings
            rebuild()
        }
    }

    func boundConnection(slotId: String) -> ConnectionSummary? {
        guard let cid = bindings[slotId] else { return nil }
        return connections.first { $0.id == cid }
    }
}

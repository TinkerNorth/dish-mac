// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import os

/// Cancellable handle for a live continuous Bonjour browser.
package struct DiscoveryBrowseHandle: Sendable {
    private let cancelAction: @Sendable () -> Void

    package init(cancel: @escaping @Sendable () -> Void) {
        cancelAction = cancel
    }

    package func cancel() {
        cancelAction()
    }
}

extension BonjourScan {

    private struct ContinuousState<Found: Sendable>: Sendable {
        var cancelled = false
        var localNetworkDenied = false
        var browser: NWBrowser?
        var txtByEndpoint: [NWEndpoint: [String: String]] = [:]
        var foundByEndpoint: [NWEndpoint: (id: String, found: Found)] = [:]
        var inFlight: [NWEndpoint: NWConnection] = [:]

        mutating func snapshotValues() -> ([Found], Bool) {
            var deduplicated: [String: Found] = [:]
            for item in foundByEndpoint.values {
                deduplicated[item.id] = item.found
            }
            return (Array(deduplicated.values), localNetworkDenied)
        }
    }

    /// Keeps `NWBrowser` live until `handle.cancel()` is called, reporting
    /// deduplicated resolved services and OS local-network denials as they arrive.
    static func browseContinuously<Found: Sendable>(
        serviceType: String,
        txtKeys: [String],
        onUpdate: @escaping @Sendable ([Found], _ localNetworkDenied: Bool) -> Void,
        make: @escaping Factory<Found>
    ) -> DiscoveryBrowseHandle {
        let box = TrackedLock(ContinuousState<Found>(), "discovery.continuousBrowse")
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: params)
        box.withLock { $0.browser = browser }

        let cancelAll: @Sendable () -> Void = {
            let resources: (NWBrowser?, [NWConnection]) = box.withLock { state in
                guard !state.cancelled else { return (nil, []) }
                state.cancelled = true
                let activeBrowser = state.browser
                let activeConns = Array(state.inFlight.values)
                state.browser = nil
                state.inFlight.removeAll()
                return (activeBrowser, activeConns)
            }
            resources.0?.cancel()
            resources.1.forEach { $0.cancel() }
        }

        browser.browseResultsChangedHandler = { results, _ in
            handleBrowseResults(results, txtKeys: txtKeys, box: box, onUpdate: onUpdate, make: make)
        }
        browser.stateUpdateHandler = { state in
            handleBrowserState(state, box: box, cancelAll: cancelAll, onUpdate: onUpdate)
        }
        browser.start(queue: .global(qos: .userInitiated))
        return DiscoveryBrowseHandle(cancel: cancelAll)
    }

    private static func handleBrowserState<Found: Sendable>(
        _ state: NWBrowser.State,
        box: TrackedLock<ContinuousState<Found>>,
        cancelAll: @escaping @Sendable () -> Void,
        onUpdate: @escaping @Sendable ([Found], _ localNetworkDenied: Bool) -> Void
    ) {
        switch state {
        case .ready:
            let snapshot = box.withLock { current -> ([Found], Bool)? in
                guard !current.cancelled else { return nil }
                return current.snapshotValues()
            }
            if let snapshot {
                onUpdate(snapshot.0, snapshot.1)
            }
        case let .waiting(error):
            log.warning("continuous mDNS browser waiting: \(String(describing: error), privacy: .public)")
            guard LocalNetworkProbe.isLocalNetworkDenial(error) else { return }
            box.withLock { $0.localNetworkDenied = true }
            cancelAll()
            onUpdate([], true)
        case let .failed(error):
            log.warning("continuous mDNS browser failed: \(String(describing: error), privacy: .public)")
            let snapshot = box.withLock { current -> ([Found], Bool)? in
                guard !current.cancelled else { return nil }
                return current.snapshotValues()
            }
            cancelAll()
            if let snapshot {
                onUpdate(snapshot.0, snapshot.1)
            }
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    private static func handleBrowseResults<Found: Sendable>(
        _ results: Set<NWBrowser.Result>,
        txtKeys: [String],
        box: TrackedLock<ContinuousState<Found>>,
        onUpdate: @escaping @Sendable ([Found], _ localNetworkDenied: Bool) -> Void,
        make: @escaping Factory<Found>
    ) {
        var toResolve: [(NWEndpoint, String, [String: String])] = []
        let activeEndpoints = Set(results.map(\.endpoint))
        let outcome: (removed: Bool, staleConns: [NWConnection], snapshot: ([Found], Bool)?) = box.withLock { state in
            guard !state.cancelled else { return (false, [], nil) }
            let staleConns = pruneRemovedEndpoints(activeEndpoints: activeEndpoints, state: &state)
            let hadRemoved = !staleConns.isEmpty || state.foundByEndpoint.keys.contains { !activeEndpoints.contains($0) }
            for result in results {
                guard case let .service(name, _, _, _) = result.endpoint else { continue }
                let txt = extractTxt(result: result, txtKeys: txtKeys)
                if state.txtByEndpoint[result.endpoint] != txt {
                    state.txtByEndpoint[result.endpoint] = txt
                    toResolve.append((result.endpoint, name, txt))
                }
            }
            return (hadRemoved, staleConns, hadRemoved ? state.snapshotValues() : nil)
        }
        outcome.staleConns.forEach { $0.cancel() }
        if outcome.removed, let snapshot = outcome.snapshot {
            onUpdate(snapshot.0, snapshot.1)
        }
        for (endpoint, name, txt) in toResolve {
            resolveContinuously(endpoint: endpoint, name: name, txt: txt, box: box, onUpdate: onUpdate, make: make)
        }
    }

    private static func pruneRemovedEndpoints(
        activeEndpoints: Set<NWEndpoint>,
        state: inout ContinuousState<some Sendable>
    ) -> [NWConnection] {
        var stale: [NWConnection] = []
        for endpoint in Array(state.txtByEndpoint.keys) where !activeEndpoints.contains(endpoint) {
            state.txtByEndpoint.removeValue(forKey: endpoint)
            state.foundByEndpoint.removeValue(forKey: endpoint)
            if let conn = state.inFlight.removeValue(forKey: endpoint) {
                stale.append(conn)
            }
        }
        return stale
    }

    private static func resolveContinuously<Found: Sendable>(
        endpoint: NWEndpoint,
        name: String,
        txt: [String: String],
        box: TrackedLock<ContinuousState<Found>>,
        onUpdate: @escaping @Sendable ([Found], _ localNetworkDenied: Bool) -> Void,
        make: @escaping Factory<Found>
    ) {
        resolveServiceEndpoint(
            endpoint,
            register: { conn in
                let cancelOutcome: (stale: NWConnection?, shouldCancelNew: Bool) = box.withLock { state in
                    if state.cancelled || state.txtByEndpoint[endpoint] != txt {
                        return (nil, true)
                    }
                    let prior = state.inFlight[endpoint]
                    state.inFlight[endpoint] = conn
                    return (prior, false)
                }
                cancelOutcome.stale?.cancel()
                if cancelOutcome.shouldCancelNew {
                    conn.cancel()
                }
            },
            completion: { ip, refused in
                let emit = box.withLock { state -> ([Found], Bool)? in
                    state.inFlight.removeValue(forKey: endpoint)
                    guard !state.cancelled else { return nil }
                    if refused {
                        state.localNetworkDenied = true
                        return ([], true)
                    }
                    guard state.txtByEndpoint[endpoint] == txt else { return nil }
                    if let ip {
                        state.foundByEndpoint[endpoint] = make(name, ip, txt)
                    }
                    return state.snapshotValues()
                }
                if let emit {
                    onUpdate(emit.0, emit.1)
                }
            }
        )
    }

    private static func extractTxt(result: NWBrowser.Result, txtKeys: [String]) -> [String: String] {
        var txt: [String: String] = [:]
        if case let .bonjour(record) = result.metadata {
            for key in txtKeys {
                if case let .string(value) = record.getEntry(for: key) {
                    txt[key] = value
                }
            }
        }
        return txt
    }
}

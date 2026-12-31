// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// A bounded Bonjour browse shared by the satellite and the Moonlight scans:
// browse one service type for a window, resolve every advertised endpoint
// to an IPv4 address, and hand each resolved service to a factory. Every
// `NWBrowser` and resolution callback runs on a background queue, so every
// mutation is funnelled through one lock, and the continuation resumes
// exactly once: when the window closes and every resolution has settled, or
// on browser failure. The browse also says whether macOS refused this app
// the local network while it ran, so a scan can say that instead of
// "nothing found".

import Foundation
import Network
import os

enum BonjourScan {
    static let defaultTimeoutMs = 4000
    /// Hard per-endpoint resolution deadline: a Bonjour result whose
    /// `NWConnection` never reaches ready or failed (host vanished mid-browse)
    /// is reported unresolved after this, so it cannot pin the scan open.
    static let resolveTimeoutMs = 3000
    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "discovery")

    typealias Factory<Found> = @Sendable (_ name: String, _ host: String, _ txt: [String: String]) -> (id: String, found: Found)

    /// What a browse learned: the services it resolved, and whether macOS
    /// refused this app the local network while it ran: the Local Network
    /// switch under Privacy & Security, or a just-installed build whose
    /// stored permission is not yet in force.
    struct Outcome<Found> {
        let found: [Found]
        let localNetworkDenied: Bool
    }

    private struct CancelState: Sendable {
        var cancelled = false
        var finish: (@Sendable () -> Void)?
    }

    /// Never throws; a missing mDNS stack, an empty LAN, or task cancellation yields cleanly.
    static func discover<Found: Sendable>(
        serviceType: String,
        txtKeys: [String],
        timeoutMs: Int = defaultTimeoutMs,
        make: @escaping Factory<Found>
    ) async -> Outcome<Found> {
        let cancelBox = TrackedLock(CancelState(), "discovery.bonjourCancel")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let collector = Collector(continuation: continuation, txtKeys: txtKeys, make: make)
                collector.start(serviceType: serviceType, timeoutMs: timeoutMs, cancelBox: cancelBox)
            }
        } onCancel: {
            let finish = cancelBox.withLock { state -> (@Sendable () -> Void)? in
                state.cancelled = true
                return state.finish
            }
            finish?()
        }
    }

    /// The resolving connection's parameters: UDP over IPv4 only. The data
    /// plane dials IPv4 literals, and a dual-stack host (Windows answers
    /// AAAA for its own name) would otherwise resolve to its link-local IPv6
    /// address and be dropped.
    static func resolveParameters() -> NWParameters {
        let params = NWParameters.udp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        return params
    }

    /// A dotted-quad IPv4 string from a resolved endpoint. The receivers feed
    /// it to `inet_pton(AF_INET, …)`, so an IPv6-only result and an unresolved
    /// name are both rejected with a log line rather than returned.
    static func ipv4(from endpoint: NWEndpoint?) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case let .ipv4(addr):
            guard addr.rawValue.count == 4 else { return nil }
            return addr.rawValue.map(String.init).joined(separator: ".")
        case let .ipv6(addr):
            log.warning("mDNS result dropped — IPv6-only endpoint \(addr.debugDescription, privacy: .public), receiver is IPv4-only")
            return nil
        case let .name(name, _):
            log.warning("mDNS result dropped — endpoint resolved to unresolved hostname \(name, privacy: .public), not an IPv4 literal")
            return nil
        @unknown default:
            return nil
        }
    }
}

extension BonjourScan {
    /// A throwaway `NWConnection` purely to resolve a Bonjour service endpoint to
    /// an IPv4 literal, calling `completion(connection, ip, refused)` at most once.
    /// `register` is handed the started connection, so whoever cancels it from there on
    /// hears of it at once, and answers whether the resolve is still wanted.
    static func resolveServiceEndpoint(
        _ endpoint: NWEndpoint,
        timeoutMs: Int = resolveTimeoutMs,
        register: (NWConnection) -> Bool,
        completion: @escaping @Sendable (_ connection: NWConnection, _ ip: String?, _ refused: Bool) -> Void
    ) {
        let conn = Outbound.hostConnection(to: endpoint, using: resolveParameters())
        let queue = DispatchQueue(label: "dish.discovery.resolve", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let reported = AtomicBool(false)
        let reportOnce: @Sendable (String?, Bool) -> Void = { ip, refused in
            guard !reported.getAndSet(true) else { return }
            timer.setEventHandler(handler: nil)
            timer.cancel()
            conn.stateUpdateHandler = nil
            conn.pathUpdateHandler = nil
            conn.cancel()
            completion(conn, ip, refused)
        }
        timer.setEventHandler { reportOnce(nil, false) }
        conn.stateUpdateHandler = { state in
            handleResolveState(state, connection: conn, reportOnce: reportOnce)
        }
        conn.pathUpdateHandler = { path in
            guard LocalNetworkProbe.isLocalNetworkDenial(path) else { return }
            log.warning("mDNS resolve refused: macOS denies this app the local network")
            reportOnce(nil, true)
        }
        // Serial with the handlers: nothing is reported before it is registered, and the deadline starts then.
        queue.sync {
            conn.start(queue: queue)
            if !register(conn) {
                conn.cancel()
            }
            timer.schedule(deadline: .now() + .milliseconds(timeoutMs))
            timer.resume()
        }
    }

    private static func handleResolveState(
        _ state: NWConnection.State,
        connection: NWConnection,
        reportOnce: @Sendable (String?, Bool) -> Void
    ) {
        switch state {
        case .ready:
            reportOnce(ipv4(from: connection.currentPath?.remoteEndpoint), false)
        case let .waiting(error):
            let path = connection.currentPath
            log.warning(
                "mDNS resolve waiting: \(String(describing: error), privacy: .public); path \(String(describing: path), privacy: .public)"
            )
            if LocalNetworkProbe.isLocalNetworkDenial(path) {
                log.warning("mDNS resolve refused: macOS denies this app the local network")
                reportOnce(nil, true)
            }
        case let .failed(error):
            log.warning("mDNS resolve failed: \(String(describing: error), privacy: .public)")
            reportOnce(nil, false)
        case .cancelled:
            reportOnce(nil, false)
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    /// Accumulates resolved services and resumes the continuation exactly once.
    private final class Collector<Found: Sendable>: Sendable {
        private struct State: Sendable {
            var found: [String: Found] = [:]
            var pending = 0
            var browseWindowClosed = false
            var resumed = false
            var localNetworkDenied = false
            var connections: [NWConnection] = []
            var timeoutTimer: (any DispatchSourceTimer)?
            var browser: NWBrowser?
        }

        private enum FinishAction {
            case ignore
            case cancelOnly(browser: NWBrowser?, connections: [NWConnection])
            case resume(Outcome<Found>, browser: NWBrowser?, connections: [NWConnection], timer: (any DispatchSourceTimer)?)
        }

        private let state = TrackedLock(State(), "discovery.bonjour")
        private let continuation: CheckedContinuation<Outcome<Found>, Never>
        private let txtKeys: [String]
        private let make: Factory<Found>

        init(continuation: CheckedContinuation<Outcome<Found>, Never>, txtKeys: [String], make: @escaping Factory<Found>) {
            self.continuation = continuation
            self.txtKeys = txtKeys
            self.make = make
        }

        deinit {
            state.withLock { $0.timeoutTimer?.cancel() }
        }

        func start(serviceType: String, timeoutMs: Int, cancelBox: TrackedLock<CancelState>) {
            let params = NWParameters()
            params.includePeerToPeer = false
            let activeBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: params)
            state.withLock { $0.browser = activeBrowser }
            activeBrowser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    self.handle(result)
                }
            }
            activeBrowser.stateUpdateHandler = { self.handleBrowserState($0) }
            let alreadyCancelled = cancelBox.withLock { cancel -> Bool in
                cancel.finish = { self.cancelNow() }
                return cancel.cancelled
            }
            guard !alreadyCancelled else {
                cancelNow()
                return
            }
            let queue = DispatchQueue.global(qos: .userInitiated)
            let timer = makeOneShotTimer(deadline: .now() + .milliseconds(timeoutMs), on: queue) { [weak self] in
                self?.finish()
            }
            let alreadyResumed = state.withLock { current -> Bool in
                guard !current.resumed else { return true }
                current.timeoutTimer = timer
                return false
            }
            guard !alreadyResumed else {
                timer.cancel()
                return
            }
            activeBrowser.start(queue: queue)
        }

        private func handleBrowserState(_ browserState: NWBrowser.State) {
            switch browserState {
            case let .waiting(error):
                browserWaiting(error)
            case let .failed(error):
                BonjourScan.log.warning("mDNS browser failed: \(String(describing: error), privacy: .public)")
                finish()
            case .setup, .ready, .cancelled:
                break
            @unknown default:
                break
            }
        }

        /// One browse result: the TXT keys asked for, then the endpoint resolved to a host.
        func handle(_ result: NWBrowser.Result) {
            guard case let .service(name, _, _, _) = result.endpoint else { return }
            var txt: [String: String] = [:]
            if case let .bonjour(record) = result.metadata {
                for key in txtKeys {
                    if case let .string(value) = record.getEntry(for: key) {
                        txt[key] = value
                    }
                }
            }
            let accepted = state.withLock { current -> Bool in
                guard !current.browseWindowClosed, !current.resumed else { return false }
                current.pending += 1
                return true
            }
            guard accepted else { return }
            let snapshot = txt
            resolveEndpoint(result.endpoint) { [weak self] host in
                guard let self else { return }
                let made = host.map { make(name, $0, snapshot) }
                let done = state.withLock { current -> Bool in
                    if let made {
                        current.found[made.id] = made.found
                    }
                    current.pending -= 1
                    return current.browseWindowClosed && current.pending == 0
                }
                if done {
                    finish()
                }
            }
        }

        /// A browser waiting on policy will not recover within the window:
        /// note the refusal and close. Any other wait is left to the window.
        func browserWaiting(_ error: NWError) {
            BonjourScan.log.warning("mDNS browser waiting: \(String(describing: error), privacy: .public)")
            guard LocalNetworkProbe.isLocalNetworkDenial(error) else { return }
            state.withLock { $0.localNetworkDenied = true }
            finish()
        }

        private func resolveEndpoint(_ endpoint: NWEndpoint, completion: @escaping @Sendable (String?) -> Void) {
            BonjourScan.resolveServiceEndpoint(
                endpoint,
                register: { conn in
                    state.withLock { current -> Bool in
                        guard !current.browseWindowClosed else { return false }
                        current.connections.append(conn)
                        return true
                    }
                },
                completion: { [weak self] _, ip, refused in
                    if refused {
                        self?.state.withLock { $0.localNetworkDenied = true }
                    }
                    completion(ip)
                }
            )
        }

        func cancelNow() {
            let settled = state.withLock { current -> FinishAction in
                current.browseWindowClosed = true
                let timer = current.timeoutTimer
                current.timeoutTimer = nil
                guard !current.resumed else { return .ignore }
                current.resumed = true
                let conns = current.connections
                let activeBrowser = current.browser
                current.browser = nil
                current.connections.removeAll()
                let out = Outcome(found: Array(current.found.values), localNetworkDenied: current.localNetworkDenied)
                return .resume(out, browser: activeBrowser, connections: conns, timer: timer)
            }
            if case let .resume(out, browser, conns, timer) = settled {
                timer?.cancel()
                browser?.cancel()
                conns.forEach { $0.cancel() }
                BonjourScan.log.info("mDNS browse cancelled")
                continuation.resume(returning: out)
            }
        }

        /// Once: when the window closes and every resolution has settled, or
        /// on failure. The first close cancels the browser and every pending
        /// connection, so a wedged one fails fast instead of holding the scan.
        func finish() {
            let action = state.withLock { current -> FinishAction in
                let firstClose = !current.browseWindowClosed
                current.browseWindowClosed = true
                guard !current.resumed else { return .ignore }
                if current.pending > 0 {
                    return firstClose ? .cancelOnly(browser: current.browser, connections: current.connections) : .ignore
                }
                current.resumed = true
                let timer = current.timeoutTimer
                current.timeoutTimer = nil
                let out = Outcome(found: Array(current.found.values), localNetworkDenied: current.localNetworkDenied)
                return .resume(out, browser: current.browser, connections: current.connections, timer: timer)
            }
            switch action {
            case .ignore:
                return
            case let .cancelOnly(browser, conns):
                browser?.cancel()
                conns.forEach { $0.cancel() }
            case let .resume(out, browser, conns, timer):
                timer?.cancel()
                browser?.cancel()
                conns.forEach { $0.cancel() }
                let summary = "\(out.found.count) service(s), local network denied: \(out.localNetworkDenied)"
                BonjourScan.log.info("mDNS browse complete — \(summary, privacy: .public)")
                continuation.resume(returning: out)
            }
        }
    }
}

extension BonjourScan.Outcome: Sendable where Found: Sendable {}

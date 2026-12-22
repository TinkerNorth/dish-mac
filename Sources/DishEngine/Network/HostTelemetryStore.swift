// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishKernel
import Foundation

/// High-frequency per-host telemetry (`latencyMs`, `retryInSeconds`) decoupled
/// from structural `ConnectionSummary` so 1 Hz RTT jitter and retry countdowns
/// never invalidate card grids, `MenuBarMenu`, `ShellView`, or `AudioPipeline`.
package struct HostLiveTelemetry: Equatable, Sendable {
    package var latencyMs: Double?
    package var retryInSeconds: Int?
    package var p99LatencyMs: Double?
    package var settledProtocolVersion: Int?
    package var activeControllers: Int?
    package var missedAcks: Int?
    package var moonlightReportsSent: Int?

    package init(
        latencyMs: Double? = nil,
        retryInSeconds: Int? = nil,
        p99LatencyMs: Double? = nil,
        settledProtocolVersion: Int? = nil,
        activeControllers: Int? = nil,
        missedAcks: Int? = nil,
        moonlightReportsSent: Int? = nil
    ) {
        self.latencyMs = latencyMs
        self.retryInSeconds = retryInSeconds
        self.p99LatencyMs = p99LatencyMs
        self.settledProtocolVersion = settledProtocolVersion
        self.activeControllers = activeControllers
        self.missedAcks = missedAcks
        self.moonlightReportsSent = moonlightReportsSent
    }
}

/// Narrow 1 Hz store for per-host latency and retry countdowns.
///
/// Satellite RTT updates arrive directly from `WifiConnection.telemetryChanged`
/// without triggering `ConnectionHub.rebuild()`. A coalesced 1 Hz poll timer
/// runs only when unpaused AND at least one Moonlight session is streaming or
/// a Satellite connection is counting down to a retry.
@MainActor
final class HostTelemetryStore: StateSource<[String: HostLiveTelemetry]> {

    private struct TrackedSubscription {
        let objectId: ObjectIdentifier
        let cancellable: AnyCancellable
    }

    private let wifi: WifiConnectionManager
    private let moonlight: MoonlightConnectionManager?
    private var cancellables = Set<AnyCancellable>()
    private var perSatelliteTelemetry: [String: TrackedSubscription] = [:]
    private var perMoonlightChanges: [String: TrackedSubscription] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var paused = false

    init(wifi: WifiConnectionManager, moonlight: MoonlightConnectionManager? = nil) {
        self.wifi = wifi
        self.moonlight = moonlight
        super.init(initial: [:])
        observePools()
    }

    /// Pause periodic polling (Moonlight RTT and retry countdowns) when no
    /// window is visible or the app is minimized/hidden; refreshes immediately
    /// when unpaused.
    func setPaused(_ isPaused: Bool) {
        guard paused != isPaused else { return }
        paused = isPaused
        if isPaused {
            stopPollTimer()
        } else {
            refresh()
        }
    }

    func refresh() {
        var next: [String: HostLiveTelemetry] = [:]
        let now = WifiConnectionManager.nowMs()
        var needsPolling = false

        for (id, conn) in wifi.connections {
            let latency = conn.hasLiveSession ? conn.latencyOneWayMs : nil
            let retry = retrySeconds(for: id, conn: conn, nowMs: now)
            if retry != nil {
                needsPolling = true
            }
            if conn.hasLiveSession {
                let summary = conn.client?.latencySummary()
                let p99 = summary?.p99RttMs.map { (($0 / 2.0) * 10).rounded() / 10 }
                let missed = conn.client?.missedAcks.get()
                next[id] = HostLiveTelemetry(
                    latencyMs: latency,
                    retryInSeconds: retry,
                    p99LatencyMs: p99,
                    settledProtocolVersion: conn.settledProtocolVersion,
                    activeControllers: conn.slotTable.boundSlotIds.count,
                    missedAcks: missed
                )
            } else if latency != nil || retry != nil {
                next[id] = HostLiveTelemetry(latencyMs: latency, retryInSeconds: retry)
            }
        }

        if let moonlight {
            for (id, conn) in moonlight.connections where conn.isStreaming {
                needsPolling = true
                let latency = conn.controlRoundTripMs.map { Double($0) / 2 }
                let reports = conn.pads.reduce(0) { $0 + conn.link.reportsSent(for: $1.number) }
                next[id] = HostLiveTelemetry(
                    latencyMs: latency,
                    retryInSeconds: nil,
                    activeControllers: conn.padCount,
                    moonlightReportsSent: reports
                )
            }
        }

        setState(next)
        syncPollTimer(needed: needsPolling && !paused)
    }

    private func observePools() {
        wifi.connectionsPublisher
            .sink { [weak self] pool in self?.subscribeToSatellites(pool) }
            .store(in: &cancellables)
        wifi.retryChanged
            .sink { [weak self] in self?.refreshIfActive() }
            .store(in: &cancellables)
        if let moonlight {
            moonlight.connectionsPublisher
                .sink { [weak self] pool in self?.subscribeToMoonlight(pool) }
                .store(in: &cancellables)
        }
    }

    private func refreshIfActive() {
        guard !paused else { return }
        refresh()
    }

    private func subscribeToSatellites(_ pool: [String: WifiConnection]) {
        for id in Array(perSatelliteTelemetry.keys) where pool[id] == nil {
            perSatelliteTelemetry.removeValue(forKey: id)
        }
        for (id, conn) in pool {
            let objectId = ObjectIdentifier(conn)
            if perSatelliteTelemetry[id]?.objectId == objectId {
                continue
            }
            let cancellable = Publishers.Merge(conn.telemetryChanged, conn.changed)
                .sink { [weak self] in self?.refreshIfActive() }
            perSatelliteTelemetry[id] = TrackedSubscription(objectId: objectId, cancellable: cancellable)
        }
        refreshIfActive()
    }

    private func subscribeToMoonlight(_ pool: [String: MoonlightConnection]) {
        for id in Array(perMoonlightChanges.keys) where pool[id] == nil {
            perMoonlightChanges.removeValue(forKey: id)
        }
        for (id, conn) in pool {
            let objectId = ObjectIdentifier(conn)
            if perMoonlightChanges[id]?.objectId == objectId {
                continue
            }
            let cancellable = conn.changed
                .sink { [weak self] in self?.refreshIfActive() }
            perMoonlightChanges[id] = TrackedSubscription(objectId: objectId, cancellable: cancellable)
        }
        refreshIfActive()
    }

    private func retrySeconds(for id: String, conn: WifiConnection, nowMs: Int64) -> Int? {
        guard conn.state == .stale || conn.state == .faltering || conn.state == .linking,
              let target = wifi.retry[id]?.nextRetryAtMs,
              target > 0 else { return nil }
        let remaining = Int((target - nowMs + 999) / 1000)
        return remaining > 0 ? remaining : nil
    }

    private func syncPollTimer(needed: Bool) {
        if needed {
            guard pollTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
            timer.resume()
            pollTimer = timer
        } else {
            stopPollTimer()
        }
    }

    private func stopPollTimer() {
        pollTimer?.cancel()
        pollTimer = nil
    }
}

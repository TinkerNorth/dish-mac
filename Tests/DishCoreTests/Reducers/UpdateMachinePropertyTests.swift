// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Deterministic stateful model-checking suite for `UpdateMachine` verifying
/// disabled-mode silence, offline gating, non-skippable required updates,
/// and monotone bounded backoff delays.
final class UpdateMachinePropertyTests: XCTestCase {

    func testUpdateMachineInvariantsAcrossTwoThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x09DA_7E06
        var gen = PropGen(seed: seed)
        let versions = ["1.0.0", "1.5.0", "1.6.0", "2.0.0"]

        for seq in 0 ..< 2000 {
            var status = UpdateStatus(phase: .idle, currentVersion: "1.5.0", checksEnabled: true, online: true)
            var trace: [String] = []
            let steps = gen.nextInt(in: 8 ... 24)
            for _ in 0 ..< steps {
                let (event, label) = randomEvent(&gen, versions: versions)
                trace.append(label)
                let before = status
                let reduced = reduceUpdate(before, event)
                status = reduced.next
                assertInvariants(
                    before: before,
                    event: event,
                    after: status,
                    effects: reduced.effects,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
        }
        var previous = 0
        for failures in 1 ... 20 {
            let delay = UpdateSchedule.backoffDelayMs(failures: failures)
            XCTAssertGreaterThanOrEqual(delay, previous)
            XCTAssertGreaterThanOrEqual(delay, UpdateSchedule.backoffBaseMs)
            XCTAssertLessThanOrEqual(delay, UpdateSchedule.backoffCapMs)
            previous = delay
        }
    }

    private func assertInvariants(
        before: UpdateStatus,
        event: UpdateEvent,
        after: UpdateStatus,
        effects: [UpdateEffect],
        ctx: (String) -> String
    ) {
        let hasFetch = effects.contains { effect in
            if case .fetchManifest = effect {
                return true
            }
            return false
        }
        if !after.checksEnabled {
            XCTAssertEqual(after.phase, .disabled, ctx("checksEnabled=false must hold phase=.disabled"))
            XCTAssertFalse(after.required, ctx("checksEnabled=false must clear required"))
            XCTAssertFalse(hasFetch, ctx("disabled must never fetch"))
        }
        if !before.online, case .checkRequested = event {
            XCTAssertFalse(hasFetch, ctx("offline must never fetch"))
        }
        if before.required, case .skipRequested = event {
            XCTAssertEqual(after, before, ctx("required update must never be skippable"))
        }
        if case .manifestArrived = event, before.phase == .checking {
            XCTAssertEqual(after.consecutiveFailures, 0, ctx("manifest arrival must reset consecutiveFailures"))
            XCTAssertEqual(after.error, .none, ctx("manifest arrival must clear error"))
        }
    }

    private func randomEvent(_ gen: inout PropGen, versions: [String]) -> (UpdateEvent, String) {
        switch gen.nextInt(in: 0 ... 5) {
        case 0:
            let en = gen.nextBool()
            let skip = gen.nextBool() ? "" : gen.pick(from: versions)
            return (.prefsChanged(checksEnabled: en, skippedVersion: skip), "prefs(\(en),\(skip))")
        case 1:
            let trig: UpdateTrigger = gen.pick(from: [.startup, .periodic, .manual, .retry])
            return (.checkRequested(trig), "req(\(trig))")
        case 2:
            let ver = gen.pick(from: versions)
            let minVer = gen.pick(from: versions)
            let manifest = UpdateManifest(
                version: ver,
                publishedAt: "2026-12-01T00:00:00Z",
                minimumSupportedVersion: minVer,
                releaseNotesUrl: "https://example.invalid/notes"
            )
            return (.manifestArrived(manifest), "manifest(\(ver),min=\(minVer))")
        case 3:
            let err: UpdateError = gen.pick(from: [.offline, .http, .manifestInvalid])
            return (.checkFailed(err), "fail(\(err))")
        case 4:
            let skip = gen.nextBool() ? "" : gen.pick(from: versions)
            return (.skipRequested(version: skip), "skip(\(skip))")
        default:
            let online = gen.nextBool()
            return (.reachabilityChanged(online: online), "online(\(online))")
        }
    }
}

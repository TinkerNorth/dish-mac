// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

/// A tracked lock serializes its holders over the value it guards,
/// and a role's queue is a plain serial queue.
final class TrackedLockTests: XCTestCase {

    func testATrackedValueLockSerialisesItsHolders() {
        let counter = TrackedLock(0, "test.valueCounter")
        hammer { counter.withLock { $0 += 1 } }
        XCTAssertEqual(counter.withLock { $0 }, Self.threads * Self.rounds)
    }

    func testATrackedVoidLockSerialisesItsHolders() {
        let counter = VoidLockedCounter(TrackedLock("test.voidCounter"))
        hammer { counter.increment() }
        XCTAssertEqual(counter.value, Self.threads * Self.rounds)
    }

    func testARoleQueueKeepsItsLabelAndQuality() {
        let queue = ThreadRole.input.queue(label: "test.roleQueue", qos: .userInteractive)
        XCTAssertEqual(queue.label, "test.roleQueue")
        XCTAssertEqual(queue.qos, .userInteractive)
    }

    func testEveryRoleHasItsOwnName() {
        let names = ThreadRole.allCases.map(\.name)
        XCTAssertEqual(Set(names).count, ThreadRole.allCases.count)
        XCTAssertEqual(ThreadRole.hidReader.name, "HidReader")
    }

    private static let threads = 4
    private static let rounds = 5000

    private func hammer(_ step: @escaping @Sendable () -> Void) {
        let group = DispatchGroup()
        for _ in 0 ..< Self.threads {
            group.enter()
            Thread {
                for _ in 0 ..< Self.rounds {
                    step()
                }
                group.leave()
            }.start()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
    }
}

private final class VoidLockedCounter: @unchecked Sendable {
    private let lock: TrackedLock<Void>
    private var count = 0

    init(_ lock: TrackedLock<Void>) {
        self.lock = lock
    }

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

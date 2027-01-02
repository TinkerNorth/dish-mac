// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Static architecture guards enforcing `dish-mac` real-time hot-path lock,
/// allocation, autoreleasepool, and `@MainActor` `CAMetalLayer` isolation
/// invariants so Round-3 fixes cannot regress.
final class HotPathGuardTests: XCTestCase {

    private static let hotPathDirectories = [
        "Sources/DishCore/Screen",
        "Sources/DishCore/Moonlight"
    ]

    private static let hotPathIndividualFiles = [
        "Sources/DishEngine/Input/PadFeed.swift",
        "Sources/DishEngine/Input/PadGate.swift",
        "Sources/DishEngine/Input/PadRecord.swift",
        "Sources/DishEngine/Input/PadFeedback.swift",
        "Sources/DishEngine/Input/GamepadInputProcessor.swift",
        "Sources/DishEngine/Screen/MediaTelemetryAccumulator.swift",
        "Sources/DishEngine/Screen/MediaWireState.swift",
        "Sources/DishEngine/Screen/ScreenMediaSession+Wire.swift",
        "Sources/DishEngine/Screen/ScreenAudioPlayer+Decode.swift",
        "Sources/DishEngine/Screen/ScreenAudioRing.swift",
        "Sources/DishEngine/Screen/ScreenOpusDecoder.swift",
        "Sources/DishEngine/Screen/ScreenOpusMultistreamBank.swift",
        "Sources/DishEngine/Screen/ScreenFrameMailbox.swift",
        "Sources/DishEngine/Screen/SimdFrameReassembler.swift",
        "Sources/DishEngine/Screen/FrameSlabPool.swift",
        "Sources/DishEngine/Screen/MediaUdpSocket.swift",
        "Sources/DishEngine/Screen/DesktopVirtualMouseDriver.swift",
        "Sources/DishEngine/Moonlight/MoonlightAudioReceiver.swift",
        "Sources/DishEngine/Moonlight/MoonlightVideoReceiver.swift",
        "Sources/DishEngine/Moonlight/MoonlightVideoReceiver+Loop.swift",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift",
        "Sources/DishEngine/Moonlight/MoonlightOutboundRing.swift",
        "Sources/DishEngine/Moonlight/MoonlightControlSession+Sends.swift",
        "Sources/DishEngine/Moonlight/MoonlightControlSession+Loop.swift",
        "Sources/DishEngine/Network/SatelliteClient+IO.swift",
        "Sources/Dish/Services/PictureCursorCompositor.swift",
        "Sources/Dish/Services/PictureRenderCore.swift",
        "Sources/Dish/Services/PictureRenderControl.swift"
    ]

    /// Hot-loop files with the enclosing loop/callback symbol whose body MUST
    /// actually invoke `autoreleasepool {` (verified structurally, not by flat
    /// substring search).
    private static let autoreleaseScopedBodies: [(file: String, anchor: String)] = [
        ("Sources/DishEngine/Screen/MediaUdpSocket.swift", "while running.get()"),
        ("Sources/DishEngine/Screen/ScreenRenderThread.swift", "while running.get()"),
        ("Sources/DishEngine/Screen/VideoToolboxDecoder.swift", "let dishVtStaticOutputCallback:"),
        ("Sources/DishEngine/Screen/VideoToolboxDecoder+Session.swift", "func decodeBuffer("),
        ("Sources/DishEngine/Network/SatelliteClient+IO.swift", "while let self, ackRunning.get()"),
        ("Sources/DishEngine/Network/SendGate.swift", "while !stopping.get()"),
        ("Sources/DishEngine/Moonlight/MoonlightAudioReceiver.swift", "while running.get()"),
        ("Sources/DishEngine/Moonlight/MoonlightControlSession+Loop.swift", "while keepRunning"),
        ("Sources/DishEngine/Moonlight/MoonlightVideoReceiver+Loop.swift", "while running.get()")
    ]

    private static let bannedPrimitives = [
        "Mutex<",
        "Mutex(",
        "NSLock(",
        "os_unfair_lock",
        "OSAllocatedUnfairLock",
        "DispatchSemaphore",
        ".sync {",
        "pthread_mutex",
        "NSRecursiveLock",
        "NSCondition"
    ]

    private static let bannedOffMainMetalLayerAccesses = [
        "layer.pixelFormat",
        "layer.colorspace",
        "layer.wantsExtendedDynamicRangeContent",
        "layer.edrMetadata",
        "layer.preferredDynamicRange",
        "layer.displaySyncEnabled",
        "layer.drawableSize",
        "layer.contentsScale",
        "layer.device"
    ]

    func testHotPathFilesUseNoRawLocksSemaphoresSyncOrSchedYield() throws {
        var files = Set(Self.hotPathIndividualFiles)
        for directory in Self.hotPathDirectories {
            for path in RepoFiles.swiftFiles(under: directory) {
                files.insert(path)
            }
        }
        XCTAssertGreaterThanOrEqual(files.count, 35, "guard must cover all real-time hot-path files")
        for file in files.sorted() {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                let hasBanned = Self.bannedPrimitives.contains { trimmed.contains($0) }
                // PadRecord's main-actor diagnostics seqlock reader is allowed to yield on torn retry.
                let hasHotSchedYield = file != "Sources/DishEngine/Input/PadRecord.swift" && trimmed.contains("sched_yield(")
                return hasBanned || hasHotSchedYield
            }
            XCTAssertEqual(offenders, [], "\(file) must not use raw locks, DispatchSemaphore, .sync {, or sched_yield")
        }
    }

    func testHotLoopBodiesStructurallyScopeObjCTemporariesInAutoreleasepool() throws {
        for entry in Self.autoreleaseScopedBodies {
            let source = try RepoFiles.read(entry.file)
            let body = try XCTUnwrap(
                Self.extractBraceBody(containing: entry.anchor, in: source),
                "\(entry.file) must contain hot loop/callback anchor '\(entry.anchor)'"
            )
            XCTAssertTrue(
                body.contains("autoreleasepool {"),
                "\(entry.file) anchor '\(entry.anchor)' must scope per-iteration ObjC temporaries inside `autoreleasepool {`"
            )
        }
    }

    func testPictureRenderCoreNeverTouchesCAMetalLayerPropertiesOffMain() throws {
        for file in [
            "Sources/Dish/Services/PictureRenderCore.swift",
            "Sources/Dish/Services/PictureCursorCompositor.swift"
        ] {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return Self.bannedOffMainMetalLayerAccesses.contains { trimmed.contains($0) }
            }
            XCTAssertEqual(
                offenders,
                [],
                "ERR-WIRE-16: \(file) (ScreenRenderThread) must NEVER read or mutate CAMetalLayer properties off @MainActor"
            )
        }
    }

    func testNoLockedBoxOnVideoRenderHotPath() throws {
        for file in [
            "Sources/Dish/Services/PictureCursorCompositor.swift",
            "Sources/Dish/Services/PictureRenderCore.swift",
            "Sources/Dish/Services/PictureRenderControl.swift"
        ] {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains("LockedBox") || trimmed.contains("TrackedLock")
            }
            XCTAssertEqual(offenders, [], "\(file) must coordinate surface mode lock-free via AtomicWord, never LockedBox or TrackedLock")
        }
    }

    func testMediaReceiveNeverConstructsScreenAudioPlayerOrTrimsSlabs() throws {
        let file = "Sources/DishEngine/Screen/ScreenMediaSession+Wire.swift"
        let offenders = try RepoFiles.offendingLines(in: file) { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { return false }
            return trimmed.contains("ScreenAudioPlayer(") || trimmed.contains("trimOversized(")
        }
        XCTAssertEqual(
            offenders,
            [],
            "ERR-WIRE-16: ThreadRole.mediaReceive must keep a persistent ScreenAudioPlayer and never trim FrameSlabPool mid-stream"
        )
        let sessionOffenders = try RepoFiles.offendingLines(in: "Sources/DishEngine/Screen/ScreenMediaSession.swift") { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { return false }
            return trimmed.contains("ScreenAudioPlayer(")
        }
        XCTAssertLessThanOrEqual(
            sessionOffenders.count,
            1,
            "ERR-WIRE-16: ScreenMediaSession must construct ScreenAudioPlayer only once in makeAudioPlayer"
        )
    }

    /// Trap 1 static guard (ARM64 `LDAPR` / x86-64 TSO): `TurnQueue.taken` must
    /// ONLY be modified via `exchange` (`__ATOMIC_ACQ_REL`), never `store`.
    func testTurnQueueOnlyModifiesTakenViaExchange() throws {
        let file = "Sources/DishEngine/Util/TurnQueue.swift"
        let source = try RepoFiles.read(file)
        let storeOffenders = try RepoFiles.offendingLines(in: file) { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { return false }
            return trimmed.contains("taken.store")
        }
        XCTAssertEqual(storeOffenders, [], "TurnQueue must release `taken` via acq_rel exchange, never store")
        XCTAssertTrue(source.contains("taken.exchange(1)"), "TurnQueue must acquire `taken` via acq_rel exchange")
        XCTAssertTrue(source.contains("taken.exchange(0)"), "TurnQueue must release `taken` via acq_rel exchange")
    }

    /// Finds the first non-comment line matching `anchor`, locates its opening
    /// `{` (or nearest enclosing brace block for lines inside a block), and
    /// returns the balanced brace-enclosed body text.
    private static func extractBraceBody(containing anchor: String, in source: String) -> String? {
        let lines = source.components(separatedBy: "\n")
        var startLineIndex: Int?
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { continue }
            if line.contains(anchor) {
                startLineIndex = idx
                break
            }
        }
        guard let startLineIndex else { return nil }
        let tail = lines[startLineIndex...].joined(separator: "\n")
        guard let openBrace = tail.firstIndex(of: "{") else { return nil }
        var depth = 0
        var idx = openBrace
        while idx < tail.endIndex {
            let ch = tail[idx]
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(tail[openBrace ... idx])
                }
            }
            idx = tail.index(after: idx)
        }
        return nil
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The rules that keep a finding fixed at its cause (CONTRIBUTING, "Zero
/// warnings" and "Shape of the code"): no lint suppressions, no deferred
/// work left as a comment, no mutable statics, and the shared singletons of
/// AppKit touched only by the app layer.
final class NoSuppressionsTests: XCTestCase {

    private var allSources: [String] {
        RepoFiles.swiftFiles(under: "Sources") + RepoFiles.swiftFiles(under: "Tests")
    }

    func testNoSwiftLintSuppressionAnywhere() throws {
        let marker = "swiftlint:" + "disable"
        for file in allSources {
            let offenders = try RepoFiles.offendingLines(in: file) { $0.contains(marker) }
            XCTAssertEqual(offenders, [], "a lint finding is fixed at its cause, never suppressed")
        }
    }

    func testNoDeferredWorkLeftInAComment() throws {
        for file in allSources where !file.hasSuffix("NoSuppressionsTests.swift") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                line.contains("// TODO") || line.contains("// FIXME") || line.contains("// HACK")
            }
            XCTAssertEqual(offenders, [], "deferred work goes in Tests/PARITY.md or an issue, not a comment")
        }
    }

    func testNoMutableStaticsInTheSources() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let declaresStaticVar = line.contains("static var ")
                let isAComputedProperty = line.contains("{") && !line.contains("=")
                return declaresStaticVar && !isAComputedProperty
            }
            XCTAssertEqual(offenders, [], "a mutable static is a singleton with the constructor hidden")
        }
    }

    func testAppKitSingletonsAreTouchedOnlyByTheAppLayer() throws {
        let engineAndCore = RepoFiles.swiftFiles(under: "Sources/DishEngine")
            + RepoFiles.swiftFiles(under: "Sources/DishCore")
            + RepoFiles.swiftFiles(under: "Sources/DishKernel")
        for file in engineAndCore {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                line.contains("NSApplication.shared") || line.contains("NSWorkspace.shared")
            }
            XCTAssertEqual(offenders, [], "the engine takes its host signals as parameters")
        }
    }

    func testNoNonisolatedUnsafeAnywhere() throws {
        let marker = "nonisolated(" + "unsafe)"
        for file in allSources where !file.hasSuffix("NoSuppressionsTests.swift") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.contains(marker)
            }
            XCTAssertEqual(offenders, [], "never use \(marker); isolate state with actors, locks, or DishAtomics")
        }
    }

    func testNoCombineObservableObjectInSources() throws {
        let legacy = ["ObservableObject", "@Published", "@ObservedObject", "@StateObject", "@EnvironmentObject"]
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return legacy.contains { trimmed.contains($0) }
            }
            XCTAssertEqual(offenders, [], "Dish 1.0 uses @Observable on macOS 14+ (D-64), never legacy Combine ObservableObject")
        }
    }

    /// Strict ratcheted allowlist of low-level C-atomic, lock, SPSC ring, IOKit,
    /// CoreAudio, IOUSBHost, POSIX socket, ENet, and NWConnection primitives
    /// permitted to declare `@unchecked Sendable` (since Swift `Synchronization`
    /// requires macOS 15+, Dish retains `DishAtomics` on macOS 14). Zero UI,
    /// DishCore, DishTokens, or DishCrashUpload types may ever appear here.
    private static let allowedUncheckedSendable: Set = [
        "Sources/DishBench/Pacer.swift:StampLog",
        "Sources/DishEngine/Audio/AudioLanes.swift:LanePacketRing",
        "Sources/DishEngine/Audio/AudioLanes.swift:LanePlayout",
        "Sources/DishEngine/Audio/AudioLanes.swift:MicCapture",
        "Sources/DishEngine/Audio/AudioPorts.swift:WindowRing",
        "Sources/DishEngine/Audio/AudioPorts.swift:MicSampleRing",
        "Sources/DishEngine/Input/DirectWrites.swift:DirectWrites",
        "Sources/DishEngine/Input/HidPadLane.swift:LaneTally",
        "Sources/DishEngine/Input/HidPadLane.swift:HidPadLane",
        "Sources/DishEngine/Input/HidPadReader.swift:IOKitHidPadReader",
        "Sources/DishEngine/Input/HidReportCapture.swift:IOKitHidReportCapture",
        "Sources/DishEngine/Input/HidReportCapture.swift:HidCaptureSession",
        "Sources/DishEngine/Input/HidReportRing.swift:HidReportRing",
        "Sources/DishEngine/Input/IOUSBHostXusbBus.swift:IOUSBHostXusbBus",
        "Sources/DishEngine/Input/IOUSBHostXusbBus.swift:IOUSBHostOutputPipe",
        "Sources/DishEngine/Input/InputPaths.swift:PathsRelay",
        "Sources/DishEngine/Input/PadActuators.swift:PadActuators",
        "Sources/DishEngine/Input/PadActuators.swift:UncheckedControllerTransfer",
        "Sources/DishEngine/Input/PadFeed.swift:PadFeed",
        "Sources/DishEngine/Input/PadFeedback.swift:FeedbackPad",
        "Sources/DishEngine/Input/PadFeedback.swift:FeedbackTally",
        "Sources/DishEngine/Input/PadGate.swift:PadGate",
        "Sources/DishEngine/Input/SteamOutput.swift:IOKitReportWriter",
        "Sources/DishEngine/Input/SteamOutput.swift:SteamOutput",
        "Sources/DishEngine/Input/SupportCaptureService.swift:SupportRelay",
        "Sources/DishEngine/Input/XusbOutput.swift:XusbOutput",
        "Sources/DishEngine/Input/XusbPadReader.swift:XusbReadLoop",
        "Sources/DishEngine/Input/XusbPadReader.swift:XusbPadReader",
        "Sources/DishEngine/Measurement/FramePathRig.swift:DirectFeed",
        "Sources/DishEngine/Measurement/FramePathRig.swift:SteamPadFeed",
        "Sources/DishEngine/Measurement/LoopbackSatellite.swift:LoopbackSatellite",
        "Sources/DishEngine/Measurement/LoopbackSatellite.swift:Downlink",
        "Sources/DishEngine/Moonlight/MoonlightControlSession.swift:MoonlightControlSession",
        "Sources/DishEngine/Moonlight/MoonlightFeedbackRouter.swift:MoonlightFeedbackPad",
        "Sources/DishEngine/Moonlight/MoonlightFeedbackRouter.swift:MoonlightFeedbackSlot",
        "Sources/DishEngine/Moonlight/MoonlightHttpTransport.swift:MoonlightHttpExchange",
        "Sources/DishEngine/Moonlight/MoonlightPadLane.swift:MoonlightLinkAtomics",
        "Sources/DishEngine/Moonlight/MoonlightPadLane.swift:MoonlightPadLane",
        "Sources/DishEngine/Moonlight/MoonlightPadLink.swift:MoonlightPadLink",
        "Sources/DishEngine/Moonlight/MoonlightRtspClient.swift:MoonlightRtspClient",
        "Sources/DishEngine/Moonlight/MoonlightRtspClient.swift:MoonlightRtspExchange",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift:UdpControlTransport",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift:MoonlightMediaPinger",
        "Sources/DishEngine/Network/BonjourScan.swift:Collector",
        "Sources/DishEngine/Network/LocalNetworkProbe.swift:Probe",
        "Sources/DishEngine/Network/SatelliteClient.swift:SatelliteClient",
        "Sources/DishEngine/Network/SendGate.swift:SatelliteSendQueue",
        "Sources/DishEngine/Network/WireTally.swift:WireTally",
        "Sources/DishEngine/Screen/MediaUdpSocket.swift:MediaUdpSocket",
        "Sources/DishEngine/Screen/ScreenAudioOutputUnit.swift:ScreenAudioOutputUnit",
        "Sources/DishEngine/Screen/ScreenAudioPlayer.swift:ScreenAudioPacketRing",
        "Sources/DishEngine/Screen/ScreenAudioPlayer.swift:ScreenAudioPlayer",
        "Sources/DishEngine/Screen/ScreenAudioRing.swift:ScreenAudioRing",
        "Sources/DishEngine/Screen/ScreenFrameMailbox.swift:DecodeCompletionRing",
        "Sources/DishEngine/Screen/ScreenFrameMailbox.swift:ScreenDecodedFrame",
        "Sources/DishEngine/Screen/ScreenMediaSession.swift:ScreenMediaSession",
        "Sources/DishEngine/Screen/ScreenOutputRouteMonitor.swift:RouteMonitorState",
        "Sources/DishEngine/Screen/ScreenOutputRouteMonitor.swift:ScreenOutputRouteMonitor",
        "Sources/DishEngine/Screen/VideoToolboxDecoder.swift:VideoToolboxDecoder",
        "Sources/DishEngine/Util/AtomicCounter.swift:AtomicCounter",
        "Sources/DishEngine/Util/AtomicCounter.swift:AtomicInt",
        "Sources/DishEngine/Util/AtomicCounter.swift:AtomicBool",
        "Sources/DishEngine/Util/AtomicCounter.swift:LockedBox",
        "Sources/DishEngine/Util/AtomicWord.swift:AtomicWord",
        "Sources/DishEngine/Util/CrashHandler.swift:CrashHandlerStorage",
        "Sources/DishEngine/Util/LockStats.swift:LockStatsRegistry",
        "Sources/DishEngine/Util/LockStats.swift:LockThreadState",
        "Sources/DishEngine/Util/QueueTicker.swift:DispatchTicker",
        "Sources/DishKernel/InMemoryRepository.swift:InMemoryRepository"
    ]

    func testUncheckedSendableIsStrictlyAllowlisted() throws {
        let declRegex = try NSRegularExpression(pattern: #"\b(?:class|struct|actor)\s+(\w+)[^\{\n]*@unchecked\s+Sendable"#)
        var actual: Set<String> = []
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let source = try RepoFiles.read(file)
            for rawLine in source.split(separator: "\n") {
                let line = String(rawLine)
                guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
                      line.contains("@unchecked Sendable") else { continue }
                let range = NSRange(line.startIndex..., in: line)
                if let match = declRegex.firstMatch(in: line, range: range),
                   let nameRange = Range(match.range(at: 1), in: line)
                {
                    actual.insert("\(file):\(line[nameRange])")
                } else {
                    XCTFail("Unrecognized @unchecked Sendable declaration in \(file): \(line)")
                }
            }
        }
        let unexpected = actual.subtracting(Self.allowedUncheckedSendable).sorted()
        let stale = Self.allowedUncheckedSendable.subtracting(actual).sorted()
        XCTAssertEqual(unexpected, [], "Unexpected @unchecked Sendable types outside the primitive allowlist")
        XCTAssertEqual(stale, [], "Stale @unchecked Sendable allowlist entries — tighten the ratchet")
    }
}

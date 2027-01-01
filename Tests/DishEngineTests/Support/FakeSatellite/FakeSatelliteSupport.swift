// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The fixture's shared vocabulary: opcodes, parsed frames, the minted
// session, the locked store every transport mutates, and the listener helper.

import CryptoKit
import DishCore
import Foundation
import Network
@testable import DishEngine

/// Close-notify reasons (contract §UDP messages, opcode 0x000F).
enum FakeSatelliteCloseReason: UInt8 {
    case shutdown = 0
    case kicked = 1
    case replaced = 2
    case unpaired = 3
}

/// Protocol-1 UDP opcodes. Topology opcodes 0x0004–0x0008 and 0x000E are
/// DELETED by the contract (REST-only topology) and deliberately absent.
enum FakeSatelliteOpcode {
    static let input: UInt16 = 0x0001
    static let heartbeat: UInt16 = 0x0002
    static let heartbeatAck: UInt16 = 0x0003
    static let rumble: UInt16 = 0x0009
    static let motion: UInt16 = 0x000A
    static let battery: UInt16 = 0x000B
    static let touchpad: UInt16 = 0x000C
    static let lightbar: UInt16 = 0x000D
    static let sessionClose: UInt16 = 0x000F
    static let triggerEffects: UInt16 = 0x0010
    static let playerLeds: UInt16 = 0x0011
    static let micAudio: UInt16 = 0x0012
    static let speakerAudio: UInt16 = 0x0013
    static let micLed: UInt16 = 0x0014
    static let hapticAudio: UInt16 = 0x0015
    static let pointer: UInt16 = 0x0016
    static let pointerRefused: UInt16 = 0x0017
    static let screenState: UInt16 = 0x0018
}

/// Parsed 16-byte touchpad payload (contract §0x000C, version 1), including
/// the trailing eventTimeMs u32 LE at offset 12.
struct FakeSatelliteTouchpadFrame: Equatable {
    let ctrlIdx: UInt8
    let flags: UInt8
    let finger0Id: UInt8
    let finger0X: Int16
    let finger0Y: Int16
    let finger1Id: UInt8
    let finger1X: Int16
    let finger1Y: Int16
    let eventTimeMs: UInt32
}

/// Parsed 19-byte POINTER payload (contract §0x000C, version 2): the click
/// moved into a buttons byte and a signed wheel was appended.
struct FakeSatellitePointerFrame: Equatable {
    let ctrlIdx: UInt8
    let fingerFlags: UInt8
    let buttons: UInt8
    let finger0Id: UInt8
    let finger0X: Int16
    let finger0Y: Int16
    let finger1Id: UInt8
    let finger1X: Int16
    let finger1Y: Int16
    let eventTimeMs: UInt32
    let scrollV: Int16
}

extension FakeSatelliteFrame.Detail {
    /// The sequence number and Opus payload of a MIC_AUDIO frame; nil for any other.
    var micPacket: (seq: UInt16, opus: Data)? {
        guard case let .micAudio(_, seq, opus) = self else { return nil }
        return (seq, opus)
    }
}

/// One successfully decrypted uplink frame, typed where the opcode is known.
struct FakeSatelliteFrame {
    enum Detail: Equatable {
        case heartbeat(screenEpoch: UInt32?)
        case input(ctrlIdx: UInt8, report: Data, extButtons: UInt32)
        case motion(ctrlIdx: UInt8, gyro: [Int16], accel: [Int16], timestampDeltaUs: UInt32)
        case battery(ctrlIdx: UInt8, level: UInt8, status: UInt8)
        case touchpad(FakeSatelliteTouchpadFrame)
        case pointer(FakeSatellitePointerFrame)
        case micAudio(ctrlIdx: UInt8, seq: UInt16, opus: Data)
        case unknown
    }

    let opcode: UInt16
    let counter: UInt32
    let payload: Data
    let detail: Detail

    static func parseDetail(opcode: UInt16, payload: Data) -> Detail {
        let base = payload.startIndex
        switch opcode {
        case FakeSatelliteOpcode.heartbeat:
            if payload.count >= 4 {
                let epoch = UInt32(payload[base]) << 24
                    | UInt32(payload[base + 1]) << 16
                    | UInt32(payload[base + 2]) << 8
                    | UInt32(payload[base + 3])
                return .heartbeat(screenEpoch: epoch)
            }
            return .heartbeat(screenEpoch: nil)
        case FakeSatelliteOpcode.input where payload.count >= 13:
            return inputFrame(payload)
        case FakeSatelliteOpcode.motion where payload.count == 17:
            let gyro = (0 ..< 3).map { Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 1 + $0 * 2)) }
            let accel = (0 ..< 3).map { Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 7 + $0 * 2)) }
            return .motion(
                ctrlIdx: payload[base],
                gyro: gyro,
                accel: accel,
                timestampDeltaUs: FakeSatelliteCrypto.readLE32(payload, at: 13)
            )
        case FakeSatelliteOpcode.battery where payload.count == 3:
            return .battery(ctrlIdx: payload[base], level: payload[base + 1], status: payload[base + 2])
        case FakeSatelliteOpcode.touchpad where payload.count == 16:
            return .touchpad(touchpadFrame(payload))
        case FakeSatelliteOpcode.touchpad where payload.count == 19:
            return .pointer(pointerFrame(payload))
        case FakeSatelliteOpcode.micAudio where payload.count > 3:
            let seq = UInt16(payload[base + 1]) << 8 | UInt16(payload[base + 2])
            return .micAudio(ctrlIdx: payload[base], seq: seq, opus: Data(payload.dropFirst(3)))
        default:
            return .unknown
        }
    }

    /// INPUT read by length, as the satellite reads it (contract §Extended
    /// buttons): 17 bytes or more carry the word, 13 to 16 read it as 0.
    private static func inputFrame(_ payload: Data) -> Detail {
        let base = payload.startIndex
        let report = Data(payload[base + 1 ..< base + 13])
        let carriesTheWord = payload.count >= 17
        let extButtons = carriesTheWord ? FakeSatelliteCrypto.readLE32(payload, at: 13) : 0
        return .input(ctrlIdx: payload[base], report: report, extButtons: extButtons)
    }

    private static func touchpadFrame(_ payload: Data) -> FakeSatelliteTouchpadFrame {
        let base = payload.startIndex
        return FakeSatelliteTouchpadFrame(
            ctrlIdx: payload[base],
            flags: payload[base + 1],
            finger0Id: payload[base + 2],
            finger0X: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 3)),
            finger0Y: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 5)),
            finger1Id: payload[base + 7],
            finger1X: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 8)),
            finger1Y: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 10)),
            eventTimeMs: FakeSatelliteCrypto.readLE32(payload, at: 12)
        )
    }

    private static func pointerFrame(_ payload: Data) -> FakeSatellitePointerFrame {
        let base = payload.startIndex
        return FakeSatellitePointerFrame(
            ctrlIdx: payload[base],
            fingerFlags: payload[base + 1],
            buttons: payload[base + 2],
            finger0Id: payload[base + 3],
            finger0X: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 4)),
            finger0Y: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 6)),
            finger1Id: payload[base + 8],
            finger1X: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 9)),
            finger1Y: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 11)),
            eventTimeMs: FakeSatelliteCrypto.readLE32(payload, at: 13),
            scrollV: Int16(bitPattern: FakeSatelliteCrypto.readLE16(payload, at: 17))
        )
    }
}

/// One minted UDP session: token, derived key, per-direction counters and
/// the reply flow learned from the last valid uplink packet. All mutation
/// happens under the store lock.
final class FakeSatelliteSession {
    let token: UInt32
    let key: SymmetricKey
    var lastUpCounter: UInt32 = 0
    var downCounter: UInt32 = 0
    var reply: NWConnection?

    init(token: UInt32, key: SymmetricKey) {
        self.token = token
        self.key = key
    }
}

/// All shared mutable harness state behind one NSCondition: transports and
/// tests mutate/read via `with`, tests block with bounded `wait(timeout:for:)`
/// (no polling sleeps anywhere).
final class FakeSatelliteStore {

    struct State {
        // Trust.
        var pairingKeyHex: String?
        var pairedDeviceId: String?
        var pairedDeviceName: String?
        var lastClientPin: String?
        var stagedApprovalKeyHex: String?
        /// The next status polls that answer with no readable body.
        var pairStatusBlips = 0
        /// Every PIN pairing answers "pending" instead of pairing.
        var answerPinWithPending = false
        /// Path B clientPin requests answer HTTP 403 `pairingWindowClosed`.
        var pairingWindowClosed = false
        /// Path B clientPin requests answer HTTP 429 `rateLimited` with this delay.
        var rateLimitRetryAfterSec: Int?
        /// Forced HTTP error on `GET /api/pair/status` (status, error, retryAfterSec).
        var pairStatusForcedError: (status: Int, error: String, retryAfterSec: Int?)?
        // Session.
        var sessions: [UInt32: FakeSatelliteSession] = [:]
        var activeToken: UInt32?
        var tokenCounter: UInt32 = 7
        var epoch: UInt16 = 1
        var controllers: [[String: Any]] = []
        var lastMouseGranted = false
        var lastScreenRequested = false
        var allowScreen = false
        var screenDenyReason = "disabledByHost"
        var screenEpoch: UInt32 = 1
        var screenStateJSON: String?
        var screenTargetsJSON: String?
        var screenStreamsJSON: String?
        var screenDisplaysJSON: String?
        var screenStreamCreateJSON: String?
        var screenStreamPatchJSON: String?
        var forcedScreenGetError: (status: Int, code: String, error: String)?
        var forcedScreenPostError: (status: Int, error: String)?
        var forcedScreenStreamPostError: (status: Int, bodyJSON: String)?
        var screenPosts: [[String: Any]] = []
        var screenStreamPosts: [[String: Any]] = []
        var screenStreamPatches: [(streamId: UInt32, body: [String: Any])] = []
        var screenStreamDeletes: [(streamId: UInt32, stopApp: String?)] = []
        var screenInputPolicyPosts: [(streamId: UInt32, body: [String: Any])] = []
        var screenPanicMutePosts: [[String: Any]] = []
        var screenOverlayPosts: [[String: Any]] = []
        var screenDeletes: [String] = []
        var screenForceDeletes: [String] = []
        var screenGets = 0
        var screenTargetsGets = 0
        var screenDisplaysGets = 0
        var screenStreamsGets = 0
        var lastSessionSaltHex: String?
        /// Knobs.
        var forced401Code: String?
        /// The range the fake accepts (contract §Versioning).
        var supportedProtocolMin = 1
        var supportedProtocol = ProtocolConstants.protocolVersion
        /// The version the last accepted offer settled on, echoed back.
        var settledProtocolVersion = 1
        /// Every offer the range refused, in order.
        var rejectedOffers: [Int] = []
        var holdNextPut: FakeSatellite.PutTarget?
        var holdNextPair = false
        var heldPairs = 0
        var shuttingDown = false
        var controllerApplyFailure: String?
        var ackEpochOverride: UInt16?
        var ackBitmapOverride: UInt16?
        var ackCountOverride: UInt8?
        var ackBackendAvailableOverride: Bool?
        /// Version 3: the probe grants the mic, the speaker and the haptics lanes.
        var controllerAudioEnabled = false
        /// 2.3.0's connection diagnostics: nil answers 404 as an older
        /// satellite does.
        var connectionDiagnostics: String?
        var diagnosticsPace = FakeAnswerPace.whole
        /// What the capabilities probe names as the satellite's version.
        var serverVersion = "1.6.0"
        /// Optional raw JSON override for `GET /api/server/capabilities`.
        var capabilitiesJSONOverride: String?
        /// When true, `GET /api/server/capabilities` answers HTTP 500 with an empty body.
        var failCapabilities = false
        // Records.
        var sessionPuts: [[String: Any]] = []
        var reconcileGets: [String] = []
        var unpairCalls: [String] = []
        var pairStatusPolls = 0
        var heartbeatCount = 0
        var catalogRequests = 0
        var diagnosticsGets: [String] = []
        var frames: [FakeSatelliteFrame] = []
        var replayDrops = 0
        var authFailDrops = 0
        var unknownTokenDrops = 0
    }

    private let condition = NSCondition()
    private var state = State()

    func with<T>(_ body: (inout State) -> T) -> T {
        condition.lock()
        defer {
            condition.broadcast()
            condition.unlock()
        }
        return body(&state)
    }

    /// Bounded wait until `predicate` holds; returns its final verdict.
    func wait(timeout: TimeInterval, for predicate: (State) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !predicate(state) {
            if !condition.wait(until: deadline) {
                return predicate(state)
            }
        }
        return true
    }
}

enum FakeSatelliteRandom {
    static func data(_ count: Int) -> Data {
        Data((0 ..< count).map { _ in UInt8.random(in: 0 ... 255) })
    }

    static func hex(_ count: Int) -> String {
        FakeSatelliteCrypto.hexString(data(count))
    }
}

/// How an answer comes: at once, not at all, or a byte at a time.
enum FakeAnswerPace {
    case whole
    case never
    case trickle
}

/// Small shared helper: start an NWListener and block (bounded) until it is
/// ready, returning the bound port.
enum FakeSatelliteNet {
    enum Failure: Error {
        case notReady(String)
    }

    /// `head`, then a byte every 50 ms for ten seconds, then the hang-up.
    static func trickle(_ head: Data, on connection: NWConnection, queue: DispatchQueue, bytes: Int = 200) {
        guard bytes > 0 else { return connection.cancel() }
        connection.send(content: head, completion: .contentProcessed { error in
            guard error == nil else { return }
            queue.asyncAfter(deadline: .now() + .milliseconds(50)) {
                trickle(Data([0x20]), on: connection, queue: queue, bytes: bytes - 1)
            }
        })
    }

    static func startAndAwaitReady(_ listener: NWListener, queue: DispatchQueue, timeout: TimeInterval = 5) throws -> UInt16 {
        let semaphore = DispatchSemaphore(value: 0)
        let failure = TestLockedBox<String?>(nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                semaphore.signal()
            case let .failed(error):
                failure.set(String(describing: error))
                semaphore.signal()
            case .cancelled:
                failure.mutate { $0 = $0 ?? "cancelled" }
                semaphore.signal()
            default:
                break
            }
        }
        listener.start(queue: queue)
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            listener.cancel()
            throw Failure.notReady("listener start timed out")
        }
        if let failed = failure.get() {
            listener.cancel()
            throw Failure.notReady(failed)
        }
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw Failure.notReady("listener has no port")
        }
        return port
    }
}

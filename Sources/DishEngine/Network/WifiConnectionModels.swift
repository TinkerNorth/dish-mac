// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// How far one satellite's live link has progressed.
enum SessionState {
    case idle
    case linking
    case live
    case faltering
    case stale
}

/// Manager policy callbacks installed at `markConnected`.
struct SessionHooks {
    var onDead: () -> Void = {}
    var onClose: (UInt8) -> Void = { _ in }
    var reconcile: () -> Void = {}
}

/// Protocol negotiation and reconcile tracking for one `WifiConnection`.
struct WifiProtocolState {
    var localSessionId: UUID?
    var connectionId: String?
    var protocolCompat: ProtocolCompat = .unknown
    var settledProtocolVersion = ProtocolConstants.protocolVersionMin
    var offeredProtocolVersion = ProtocolConstants.protocolVersion
    var lastHeartbeatAck: HeartbeatAck?
    var lastAppliedEpoch = -1
    var reconcileInFlight = false
    var rekeyRequested = false
    var lastScreenEpoch: UInt32 = 0
}

/// Host feature grants and audio/screen capabilities for one `WifiConnection`.
struct WifiSessionGrants {
    var mouseControlGranted = false
    var mouseControlDenyReason: String?
    var keyboardControlGranted = false
    var clipboardGranted = false
    var pointerRefused = false
    var screenAccess = ScreenAccessFacts()
    var hostAudio = HostAudioVerdict.none

    mutating func resetForTeardown() {
        mouseControlGranted = false
        mouseControlDenyReason = nil
        keyboardControlGranted = false
        clipboardGranted = false
        pointerRefused = false
        screenAccess.screenGranted = false
        screenAccess.screenDenyReason = nil
        hostAudio = .none
    }
}

/// Session capacity, close/error diagnostics, backend health, and latency samples.
struct WifiSessionHealth {
    var otherSlots = 0
    var maxControllers = ProtocolConstants.maxControllersPerConnection
    var lastCloseReason: CloseReason?
    var pcBusy = false
    var identityChanged = false
    var probedBackendAvailable: Bool?
    var backendApplyUnavailable = false
    var backendUnavailable = false
    var latencyOneWayMs: Double?
    var latencySamples = 0

    var capabilitiesBackendAvailable: Bool? {
        backendApplyUnavailable ? false : probedBackendAvailable
    }

    var hasBackendState: Bool {
        probedBackendAvailable != nil || backendApplyUnavailable || backendUnavailable
    }

    mutating func resetBackendState() {
        probedBackendAvailable = nil
        backendApplyUnavailable = false
        backendUnavailable = false
    }

    @discardableResult
    mutating func refreshBackendUnavailable(ack: HeartbeatAck?) -> Bool {
        let next = isSatelliteBackendUnavailable(
            capabilitiesBackendAvailable: capabilitiesBackendAvailable,
            ackBackendAvailable: ack?.backendAvailable,
            ackActiveControllers: ack.map { Int($0.activeCount) }
        )
        guard next != backendUnavailable else { return false }
        backendUnavailable = next
        return true
    }
}

/// Pending per-slot REST convergence indices and in-flight submitted slots.
struct WifiSlotSyncState {
    var pendingIndices: Set<Int> = []
    var slotRequests: [Int: SubmittedSlot] = [:]
}

/// Manager callback hooks installed on a `WifiConnection`.
struct WifiSessionCallbacks {
    var onTopologyChanged: (() -> Void)?
    var onRekeyNeeded: (() -> Void)?
    var onSessionClose: ((CloseReason) -> Void)?
    var onClientChanged: (() -> Void)?
    var onScreenStateNotice: ((UInt32) -> Void)?
    var onScreenGrantChanged: (() -> Void)?
    var onSessionModeNotice: ((SessionModePacket) -> Void)?
    var onClipboardChunk: ((ClipboardChunkPacket) -> Void)?
    var hooks = SessionHooks()
}

/// Consolidated mutable session state owned by `WifiConnection` so the connection
/// keeps `<= 18` stored properties and `<= 4` cross-extension mutable vars.
struct WifiSessionState {
    var proto = WifiProtocolState()
    var grants = WifiSessionGrants()
    var health = WifiSessionHealth()
    var sync = WifiSlotSyncState()
    var callbacks = WifiSessionCallbacks()
    var returnPaths: ReturnPathHandlers
    var aliveTask: Task<Void, Never>?
    var suppressStructuralChanges = false

    @MainActor
    init(audio: PadAudioTable) {
        returnPaths = ReturnPathHandlers(audio: audio)
    }

    mutating func resetForTeardown() {
        proto.localSessionId = nil
        proto.connectionId = nil
        proto.lastHeartbeatAck = nil
        proto.lastAppliedEpoch = -1
        proto.reconcileInFlight = false
        proto.lastScreenEpoch = 0
        sync.pendingIndices = []
        sync.slotRequests = [:]
        grants.resetForTeardown()
        health.otherSlots = 0
        health.resetBackendState()
        callbacks.hooks = SessionHooks()
        health.latencyOneWayMs = nil
        health.latencySamples = 0
    }
}

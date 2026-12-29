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

    mutating func setScreenCapabilities(
        hostScreenPresent: Bool,
        hostScreenSupported: Bool,
        hostScreenAvailable: Bool,
        hostSoundSupported: Bool,
        hostSoundAvailable: Bool,
        hostPipeline: HostPipelineCapabilities?
    ) -> Bool {
        var next = grants.screenAccess
        next.hostScreenPresent = hostScreenPresent
        next.hostScreenSupported = hostScreenSupported
        next.hostScreenAvailable = hostScreenAvailable
        next.hostSoundSupported = hostSoundSupported
        next.hostSoundAvailable = hostSoundAvailable
        next.hostPipeline = hostPipeline
        guard next != grants.screenAccess else { return false }
        grants.screenAccess = next
        return true
    }

    mutating func setScreenGrant(_ grant: HostFeatureGrant, client: SatelliteClient?) -> Bool {
        var next = grants.screenAccess
        next.screenGranted = grant.granted
        next.screenDenyReason = grant.granted ? nil : grant.reason
        let didChange = next != grants.screenAccess
        if didChange {
            grants.screenAccess = next
        }
        client?.setScreenHeartbeatState(granted: next.screenGranted, epoch: proto.lastScreenEpoch)
        return didChange
    }

    mutating func markBackendApplySucceeded() -> Bool {
        guard health.backendApplyUnavailable || health.probedBackendAvailable == false else { return false }
        health.backendApplyUnavailable = false
        if health.probedBackendAvailable == false {
            health.probedBackendAvailable = true
        }
        return health.refreshBackendUnavailable(ack: proto.lastHeartbeatAck)
    }

    mutating func setFeedbackRoutes(_ routes: FeedbackRoutes, client: SatelliteClient?) {
        returnPaths.rumble = routes.rumble
        returnPaths.lightbar = routes.lightbar
        returnPaths.triggerEffects = routes.triggerEffects
        returnPaths.playerLeds = routes.playerLeds
        if let client {
            returnPaths.install(on: client)
        }
    }

    mutating func pollSnapshotsAndRekey(live: SatelliteClient) -> (structuralChanged: Bool, needsRekey: Bool) {
        let ack = live.heartbeatAckSnapshot()
        proto.lastHeartbeatAck = ack
        var structuralChanged = health.refreshBackendUnavailable(ack: ack)
        let nextOther = ack?.otherSlots ?? 0
        if nextOther != health.otherSlots {
            health.otherSlots = nextOther
            structuralChanged = true
        }
        let wantsRekey = counterNeedsRepush(live.sendCounter)
        var fireRekey = false
        if wantsRekey, !proto.rekeyRequested {
            proto.rekeyRequested = true
            fireRekey = true
        } else if !wantsRekey {
            proto.rekeyRequested = false
        }
        return (structuralChanged, fireRekey)
    }

    mutating func recordLatencySample(p50OneWayMs: Double?, samples: Int) -> Bool {
        let rounded = p50OneWayMs.map { ($0 * 10).rounded() / 10 }
        health.latencySamples = samples
        guard rounded != health.latencyOneWayMs else { return false }
        health.latencyOneWayMs = rounded
        return true
    }

    func shouldReconcile(appliedSlots: [DesiredSlot]) -> Bool {
        guard !proto.reconcileInFlight, let ack = proto.lastHeartbeatAck else { return false }
        return reconcileNeeded(
            serverEpoch: Int(ack.epoch),
            serverBitmap: Int(ack.bitmap),
            lastAppliedEpoch: proto.lastAppliedEpoch,
            expectedBitmap: expectedBitmap(appliedSlots)
        )
    }
}

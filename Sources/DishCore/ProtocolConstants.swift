// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The protocol constants and the tiny wire-string mappers shared by the wire
// layer, the REST DTO parsers and the pure reducers: the client-side subset of
// satellite/src/core/types.h. See satellite/docs/contract.md.

import Foundation

/// Wire and REST constants (contract SSOT: `satellite/docs/contract.md`).
public enum ProtocolConstants {

    /// The newest protocol version this client speaks. It rides in every
    /// pairing and session request as the offer; the satellite settles each
    /// session on it or answers 409 with its own range (contract
    /// §Versioning, `settleAccepted` / `settleRejected`). Version 2 reshaped
    /// 0x000C into the POINTER frame and added the feedback return paths;
    /// version 3 added HAPTIC_AUDIO with no frame change; version 4 put the
    /// extended-buttons word behind the INPUT report and added the
    /// `extendedButtons` cap; version 5 adds session-scoped MSG_POINTER
    /// (0x0016), MSG_POINTER_REFUSED (0x0017) and `disabledByHost`; version 6
    /// adds screen, sound and apps (`hostFeatures.screen`, `/api/screen*`,
    /// media lane, 4-byte screen-epoch HEARTBEAT and SCREEN_STATE 0x0018);
    /// version 7 adds desktop keyboard/text/pointer/touch/pen/clipboard/
    /// mode sync (`0x0019`–`0x0020`, `0x0016` 24-byte extension), 32-byte
    /// `sessionSalt`, AV1/4:4:4/5.1/7.1, and standard cursor shapes (`0x07`);
    /// version 8 adds multi-stream fan-out (`/api/screen/streams*`,
    /// `/api/screen/displays`, `/api/screen/roster/panic-mute`), input policy
    /// control, native Dish Cast deduplication, and structured app artwork.
    public static let protocolVersion = 8

    /// The oldest version this client still speaks end to end. A session
    /// settled on 1 streams the 16-byte TOUCHPAD frame and gets no feedback
    /// return paths; the client never offers below this.
    public static let protocolVersionMin = 1

    /// What an absent `protocolVersion` field means: a peer from before
    /// versioning (contract §Versioning).
    public static let protocolVersionWhenAbsent = 1

    /// What an absent `catalogVersion` field means: the legacy catalog of two
    /// types with no `emulates` (contract §Catalog).
    public static let catalogVersionWhenAbsent = 1

    /// Whether a settled session speaks the version-2 frames. Every version
    /// gate in the client goes through this.
    public static func settledSpeaksV2(_ settledVersion: Int) -> Bool {
        settledVersion >= 2
    }

    /// Whether a settled session carries the extended-buttons word behind
    /// the INPUT report (contract §Extended buttons).
    public static func settledSpeaksV4(_ settledVersion: Int) -> Bool {
        settledVersion >= 4
    }

    /// Whether a settled session speaks protocol 5 (session-scoped
    /// MSG_POINTER 0x0016, MSG_POINTER_REFUSED 0x0017 and `disabledByHost`).
    public static func settledSpeaksV5(_ settledVersion: Int) -> Bool {
        settledVersion >= 5
    }

    /// Whether a settled session speaks protocol 6 (screen, sound and apps:
    /// `hostFeatures.screen`, 4-byte screen-epoch HEARTBEAT and SCREEN_STATE 0x0018).
    public static func settledSpeaksV6(_ settledVersion: Int) -> Bool {
        settledVersion >= 6
    }

    /// Whether a settled session speaks protocol 7 (24-byte MSG_POINTER,
    /// keyboard/text/abs-pointer/rel-pointer/touch/pen/clipboard/session-mode
    /// `0x0019`–`0x0020`, 32-byte `sessionSalt`, AV1/4:4:4/5.1/7.1).
    public static func settledSpeaksV7(_ settledVersion: Int) -> Bool {
        settledVersion >= 7
    }

    /// Whether a settled session speaks protocol 8 (multi-stream fan-out,
    /// virtual displays, input policy roster, and structured Cast targets).
    public static func settledSpeaksV8(_ settledVersion: Int) -> Bool {
        settledVersion >= 8
    }

    /// The MSG_INPUT payload a settled session sends: 13 bytes before
    /// version 4, 17 from it.
    public static func inputPayloadBytes(settledVersion: Int) -> Int {
        settledSpeaksV4(settledVersion) ? inputPayloadBytesV4 : inputPayloadBytes
    }

    // MARK: - UDP opcodes (contract §UDP messages)

    // Topology-mutation opcodes 0x0004 (ADD), 0x0005 (REMOVE), 0x0006 (ACK),
    // 0x0007 (SERVER_STATUS), 0x0008 (TYPE) and 0x000E (CAPS_UPDATE) are
    // DELETED in protocol-1 — they are intentionally NOT defined here so a
    // stray reference fails to compile. Topology mutation is REST-only, and
    // server status rides in every enriched heartbeat ack.

    /// c→s: ctrlIdx(1) + GamepadReport(12, XUSB layout, LE), and on a session
    /// settled on version 4 or later the extended-buttons word (u32 LE)
    /// behind it; the receiver tells the two shapes apart by length.
    public static let msgInput: UInt16 = 0x0001
    /// c→s: empty payload.
    public static let msgHeartbeat: UInt16 = 0x0002
    /// s→c: enriched ack — see `HeartbeatAck`.
    public static let msgHeartbeatAck: UInt16 = 0x0003
    /// s→c: ctrlIdx(1) + strong/weak/durationMs (3 × u16 BE).
    public static let msgRumble: UInt16 = 0x0009
    /// c→s: ctrlIdx(1) + gyro/accel (6 × i16 LE) + timestampDeltaUs(u32 LE).
    public static let msgMotion: UInt16 = 0x000A
    /// c→s: ctrlIdx(1) + level(1) + status(1).
    public static let msgBattery: UInt16 = 0x000B
    /// c→s: ctrlIdx(1) + 15 bytes on a version-1 session
    /// (`Encoders.touchpadPayload`), ctrlIdx(1) + 18 bytes on version 2 and
    /// later (`Encoders.pointerPayload`); the receiver tells them apart by
    /// length.
    public static let msgTouchpad: UInt16 = 0x000C
    /// s→c: ctrlIdx(1) + r(1) + g(1) + b(1).
    public static let msgLightbar: UInt16 = 0x000D
    /// s→c: reason(1) — see `CloseReason`.
    public static let msgSessionClose: UInt16 = 0x000F
    /// s→c (version 2): ctrlIdx(1) + left block(11) + right block(11), the
    /// DualSense trigger-effect fields verbatim. Sent only to a session whose
    /// descriptor advertised `triggerEffects`.
    public static let msgTriggerEffects: UInt16 = 0x0010
    /// s→c (version 2): ctrlIdx(1) + ledMask(1), bit 0 the leftmost LED. Sent
    /// only to a session whose descriptor advertised `playerLeds`.
    public static let msgPlayerLeds: UInt16 = 0x0011
    /// c→s (version 2): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet of
    /// the pad's microphone. Gated on `mic`.
    public static let msgMicAudio: UInt16 = 0x0012
    /// s→c (version 2): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet for
    /// the pad's speaker. Gated on `speaker`.
    public static let msgSpeakerAudio: UInt16 = 0x0013
    /// s→c (version 2): ctrlIdx(1) + state(1: 0 off, 1 on, 2 pulse), the
    /// mic-mute lamp. Gated on `mic`.
    public static let msgMicLed: UInt16 = 0x0014
    /// s→c (version 3): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet of
    /// the DualSense haptics lanes. Gated on `hapticAudio`.
    public static let msgHapticAudio: UInt16 = 0x0015
    /// c→s (version 5): session-scoped pointer frame with NO ctrlIdx:
    /// 18-byte TouchpadReportV2 directly (`Encoders.sessionPointerPayload`).
    public static let msgPointer: UInt16 = 0x0016
    /// s→c (version 5): 1-byte `uint8_t state` (`1` = active/refused by UIPI,
    /// `0` = cleared).
    public static let msgPointerRefused: UInt16 = 0x0017
    /// s→c (version 6): 4-byte `screenEpoch` (u32 BE). Sent to sessions that
    /// hold the `screen` grant when the screen epoch moves, or in answer to a
    /// HEARTBEAT whose screen epoch differs.
    public static let msgScreenState: UInt16 = 0x0018
    /// c→s (version 7): 10-byte USB HID Usage Page 0x07 key event.
    public static let msgKeyboard: UInt16 = 0x0019
    /// c→s (version 7): 4 + N byte UTF-8 text commit (`1 <= N <= 256`).
    public static let msgText: UInt16 = 0x001A
    /// c→s (version 7): 16-byte normalized `0..65535` absolute pointer + buttons + 2D wheel.
    public static let msgPointerAbs: UInt16 = 0x001B
    /// c→s (version 7): 14-byte raw relative FPS mouse delta + 5 buttons + 2D wheel.
    public static let msgPointerRel: UInt16 = 0x001C
    /// c→s (version 7): 4 + 14*N byte multi-touch contacts (`1 <= N <= 10`).
    public static let msgTouch: UInt16 = 0x001D
    /// c→s (version 7): 18-byte pen/stylus input.
    public static let msgPen: UInt16 = 0x001E
    /// Bi (version 7): 10 + N byte opt-in UTF-8 clipboard chunk (`0 <= N <= 1400`, cap 64 KiB).
    public static let msgClipboard: UInt16 = 0x001F
    /// Bi (version 7): 8-byte Game Mode vs. Desktop Mode sync (`mode`, `reason`, `flags`, `screenEpoch`).
    public static let msgSessionMode: UInt16 = 0x0020

    // MARK: - Wire sizes (contract §Crypto / §UDP messages)

    /// Cleartext packet header: token(4 BE) + counter(4 BE).
    public static let headerSize = 8
    /// Inner frame header: msgType(2 BE) + msgLen(2 BE).
    public static let innerHeaderSize = 4
    /// Poly1305 authentication tag appended to every ciphertext.
    public static let authTagSize = 16
    /// pairingKey / sessionKey length in bytes.
    public static let cryptoKeySize = 32
    /// ChaCha20-Poly1305-IETF nonce length in bytes.
    public static let cryptoNonceSize = 12
    /// HKDF salt minted by the server per session PUT (8 B on v1–v6, 32 B on v7+).
    public static let sessionSaltSize = 8
    public static let sessionSaltSizeV7 = 32
    /// Protocol 7 extended MSG_POINTER payload size (`18 B + scrollH(2) + eventTimeUs(4)`).
    public static let pointerPayloadBytesV7 = 24
    public static let keyboardPayloadBytes = 10
    public static let textHeaderBytes = 4
    public static let textMaxUtf8Bytes = 256
    public static let pointerAbsPayloadBytes = 16
    public static let pointerRelPayloadBytes = 14
    public static let touchHeaderBytes = 4
    public static let touchContactBytes = 14
    public static let touchMaxContacts = 10
    public static let penPayloadBytes = 18
    public static let clipboardHeaderBytes = 10
    public static let clipboardMaxChunkBytes = 1400
    public static let clipboardMaxTotalBytes = 65536
    public static let sessionModePayloadBytes = 8

    /// MSG_INPUT inner payload: ctrlIdx(1) + XUSB report(12 LE).
    public static let inputPayloadBytes = 13
    /// MSG_INPUT inner payload on a session settled on version 4 or later:
    /// the 13 bytes above + extButtons(u32 LE).
    public static let inputPayloadBytesV4 = 17
    /// MSG_MOTION inner payload: ctrlIdx(1) + 6 × i16 LE + u32 LE.
    public static let motionPayloadBytes = 17
    /// MSG_BATTERY inner payload: ctrlIdx(1) + level(1) + status(1).
    public static let batteryPayloadBytes = 3
    /// MSG_TOUCHPAD payload length AFTER the 1-byte ctrlIdx: flags(1) +
    /// f0(id1+x2+y2) + f1(id1+x2+y2) + eventTimeMs(u32 LE) = 15 bytes
    /// (16 with ctrlIdx). The trailing eventTimeMs is the protocol-1 addition
    /// (was 12); the server requires msgLen >= 16 inner, so a legacy 12-byte
    /// body is dropped.
    public static let touchpadPayloadBytes = 15
    /// The POINTER shape of MSG_TOUCHPAD (version 2), AFTER the 1-byte
    /// ctrlIdx: fingerFlags(1) + buttons(1) + f0(id1+x2+y2) + f1(id1+x2+y2)
    /// + eventTimeMs(u32 LE) + scrollV(i16 LE) = 18 bytes (19 with ctrlIdx).
    /// The click moved out of the finger flags into the buttons byte.
    public static let pointerPayloadBytes = 18
    /// POINTER fingerFlags bits.
    public static let pointerFinger0Active: UInt8 = 0x01
    public static let pointerFinger1Active: UInt8 = 0x02
    /// POINTER buttons bits.
    public static let pointerButtonLeft: UInt8 = 0x01
    public static let pointerButtonRight: UInt8 = 0x02
    public static let pointerButtonMiddle: UInt8 = 0x04
    /// POINTER scrollV is an event: one wheel notch is 120, a resend is 0.
    public static let scrollUnitsPerNotch: Int16 = 120
    /// MSG_HEARTBEAT_ACK payload: backendAvailable(1) + count(1) +
    /// epoch(u16 BE) + bitmap(u16 BE). Drives the reconcile loop.
    public static let heartbeatAckPayloadBytes = 6
    /// MSG_RUMBLE payload: ctrlIdx(1) + strong(2 BE) + weak(2 BE) + dur(2 BE).
    public static let rumblePayloadBytes = 7
    /// MSG_LIGHTBAR payload: ctrlIdx(1) + r(1) + g(1) + b(1).
    public static let lightbarPayloadBytes = 4
    /// One DualSense trigger-effect block: the mode byte plus ten parameters.
    public static let triggerEffectBlockBytes = 11
    /// MSG_TRIGGER_EFFECTS payload: ctrlIdx(1) + left(11) + right(11).
    public static let triggerEffectsPayloadBytes = 1 + 2 * triggerEffectBlockBytes
    /// MSG_PLAYER_LEDS payload: ctrlIdx(1) + ledMask(1).
    public static let playerLedsPayloadBytes = 2
    /// MSG_MIC_LED payload: ctrlIdx(1) + state(1).
    public static let micLedPayloadBytes = 2
    /// MSG_POINTER_REFUSED payload: state(1) — 1 refused, 0 cleared.
    public static let pointerRefusedPayloadBytes = 1
    /// MSG_HEARTBEAT payload on protocol 6 with `screen` grant: screenEpoch(u32 BE).
    public static let heartbeatV6PayloadBytes = 4
    /// MSG_SCREEN_STATE payload (version 6): screenEpoch(u32 BE).
    public static let screenStatePayloadBytes = 4
    /// Default UDP port for the protocol-6 media lane (the stream offer names it).
    public static let defaultScreenPort: UInt16 = 9880

    // MARK: - Datagram ceiling (contract §Crypto)

    /// One Ethernet MTU in either direction, so a full audio frame crosses a
    /// LAN without fragmenting. A longer datagram is truncated on read and
    /// fails the AEAD.
    public static let udpDatagramMaxBytes = 1500
    /// What the crypto framing leaves for `msgType | msgLen | payload`'s
    /// payload: 1500 − header(8) − inner header(4) − tag(16).
    public static let udpMaxInnerPayloadBytes = udpDatagramMaxBytes - headerSize - innerHeaderSize - authTagSize

    // MARK: - Liveness (contract §Liveness)

    /// Heartbeat cadence — 2000 ms (NOT the 250 ms the pre-contract docs claimed).
    public static let heartbeatIntervalMs = 2000
    /// Consecutive missed acks before the link displays "not responding".
    public static let heartbeatMissNotResponding = 2
    /// Consecutive missed acks before the link counts as dead.
    public static let heartbeatMissMax = 5
    // (The satellite's REST-liveness reaper grace — 15 s of provisional
    // liveness after a session PUT — is server-side policy the client never
    // consults; its former mirror constant here was dropped as dead, W4C-F1.)

    // MARK: - Latency readout (dish-linux Util/LatencyWindow.h; android #138)

    /// Sliding heartbeat-RTT window capacity — 64 samples span ~2 min at the
    /// 2 s cadence, so the median answers "now", not "since session open".
    public static let latencyWindowCapacity = 64

    // MARK: - Send-counter exhaustion (contract §Crypto)

    /// Clients SHOULD proactively re-PUT (fresh token/salt/key; counters back
    /// to 1) once the UDP send counter crosses this — a counter can never wrap.
    /// See `counterNeedsRepush(_:)`.
    public static let counterRepushThreshold: UInt32 = 0xF000_0000

    // MARK: - Controller capability bits (descriptor caps word)

    public static let capAnalogTriggers: UInt16 = 0x0001
    public static let capRumble: UInt16 = 0x0002
    public static let capMotion: UInt16 = 0x0004
    public static let capLightbar: UInt16 = 0x0008
    /// Version-2 actuators. A cap advertises what THIS client can land on the
    /// pad; the satellite sends 0x0010 / 0x0011 only to a session that claimed
    /// it.
    public static let capTriggerEffects: UInt16 = 0x0010
    public static let capPlayerLeds: UInt16 = 0x0020
    /// Controller audio, each direction its own claim: `mic` sources
    /// MSG_MIC_AUDIO (and takes the mic-lamp return path), `speaker` accepts
    /// MSG_SPEAKER_AUDIO.
    public static let capMic: UInt16 = 0x0040
    public static let capSpeaker: UInt16 = 0x0080
    /// Version 3: this client plays the haptic waveform into the pad's own
    /// audio function. Without the claim the host reduces the lanes to
    /// MSG_RUMBLE.
    public static let capHapticAudio: UInt16 = 0x0100
    /// Version 4: this slot's pad sources the INPUT extended-buttons word.
    /// A claim, not a receive gate: the host reads the word whatever the
    /// cap says.
    public static let capExtendedButtons: UInt16 = 0x0200

    // MARK: - Extended buttons (contract §Extended buttons), in SDL's names
}

public extension ProtocolConstants {
    static let extButtonRightPaddle1: UInt32 = 0x0001
    static let extButtonLeftPaddle1: UInt32 = 0x0002
    static let extButtonRightPaddle2: UInt32 = 0x0004
    static let extButtonLeftPaddle2: UInt32 = 0x0008
    static let extButtonMisc1: UInt32 = 0x0010
    static let extButtonLeftPadClick: UInt32 = 0x0020
    static let extButtonRightPadClick: UInt32 = 0x0040
    static let extButtonLeftTriggerClick: UInt32 = 0x0080
    static let extButtonRightTriggerClick: UInt32 = 0x0100
    static let extButtonLeftStickTouch: UInt32 = 0x0200
    static let extButtonRightStickTouch: UInt32 = 0x0400
    static let extButtonLeftGripTouch: UInt32 = 0x0800
    static let extButtonRightGripTouch: UInt32 = 0x1000
    /// The bits above are the word; a sender writes the rest as 0.
    static let extButtonsKnownMask: UInt32 = 0x1FFF

    // MARK: - Controller types (catalog ids / descriptor `type`)

    static let controllerTypeXbox: UInt8 = 0
    static let controllerTypePlayStation: UInt8 = 1
    static let controllerTypeDualSense: UInt8 = 2
    static let controllerTypeSwitchPro: UInt8 = 3
    /// Version 4: the DualSense with the four paddles the extended-buttons
    /// word carries. Listed last by the catalog and never a client's default.
    static let controllerTypeDualSenseEdge: UInt8 = 4

    /// A session carries at most 16 controller slots (also the enriched-ack
    /// bitmap breadth).
    static let maxControllersPerConnection = 16

    // MARK: - Battery wire constants

    /// `level` byte meaning "percentage unknown" (status may still be known).
    static let batteryLevelUnknown: UInt8 = 0xFF

    // MARK: - 401 machine-readable causes (contract §Error model)

    /// Either code is TERMINAL: drop the key, surface "re-pair needed", stop
    /// retrying. Carried in the 401 body `{"error":"unauthorized","code":...}`.
    static let authCodeNotPaired = "NOT_PAIRED"
    static let authCodeBadProof = "BAD_PROOF"
    /// 403 machine-readable code on `/api/screen*` when the session lacks the `screen` grant.
    static let screenNotGrantedCode = "SCREEN_NOT_GRANTED"
    /// Protocol 8 structured error codes (`{ "ok": false, "error": "...", "code": "..." }`).
    static let forbiddenCode = "FORBIDDEN"
    static let takeoverRequiresAdminCode = "TAKEOVER_REQUIRES_ADMIN"
    static let unknownDisplayCode = "UNKNOWN_DISPLAY"
    static let unknownAppCode = "UNKNOWN_APP"
    static let unknownTargetCode = "UNKNOWN_TARGET"
    static let virtualDisplayLimitReachedCode = "VIRTUAL_DISPLAY_LIMIT_REACHED"
    static let sessionStartedByOtherCode = "SESSION_STARTED_BY_OTHER"
    static let nothingPlayableCode = "NOTHING_PLAYABLE"
    static let streamLimitReachedCode = "STREAM_LIMIT_REACHED"
    static let castLimitReachedCode = "CAST_LIMIT_REACHED"
    static let virtualDisplayDriverOutdatedCode = "VIRTUAL_DISPLAY_DRIVER_OUTDATED"
    static let virtualDisplayDriverUnavailableCode = "VIRTUAL_DISPLAY_DRIVER_UNAVAILABLE"
    static let encoderCapacityExhaustedCode = "ENCODER_CAPACITY_EXHAUSTED"
    /// 403 / 429 machine-readable pairing policy & rate-limit error codes.
    static let pairingWindowClosedError = "pairingWindowClosed"
    static let rateLimitedError = "rateLimited"
    static let pinBurnedError = "pinBurned"
    static let pakeConfirmFailedCode = "pakeConfirmFailed"

    // MARK: - Host-feature deny reasons (protocol constants, never localized)

    static let hostDenyNotSupported = "notSupported"
    static let hostDenyDisabledByHost = "disabledByHost"
    static let hostDenyBackendUnavailable = "backendUnavailable"
    static let hostDenyDenied = "denied"
}

/// Battery status byte on the wire — must match `satellite/src/core/types.h`
/// (`BATTERY_STATUS_*`). Values are stable across platforms.
public enum BatteryStatus: UInt8, Sendable {
    case unknown = 0
    case discharging = 1
    case charging = 2
    case full = 3
    case wired = 4
}

/// Per-controller apply outcome from the session PUT / per-controller PUT
/// response. The wire form is the lowercase string (protocol constant, never
/// localized); the numeric code mirrors satellite `APPLY_*` so error mappings
/// stay re-keyable onto strings.
public enum ApplyResult: UInt8, Sendable {
    case ok = 0
    case noSlots = 1
    case pluginFailed = 2
    case replugFailed = 3
    case backendUnavailable = 4
    case invalidType = 5
    case invalidIndex = 6
    /// An unrecognised string a newer server invented — treated as not-live
    /// rather than guessing success/failure.
    case unknown = 0xFF

    /// The wire string for this result (`"ok"`, `"noSlots"`, …).
    public var wireName: String {
        switch self {
        case .ok: "ok"
        case .noSlots: "noSlots"
        case .pluginFailed: "pluginFailed"
        case .replugFailed: "replugFailed"
        case .backendUnavailable: "backendUnavailable"
        case .invalidType: "invalidType"
        case .invalidIndex: "invalidIndex"
        case .unknown: "unknown"
        }
    }

    /// Parse a wire apply-result string. Unrecognised strings map to
    /// `.unknown` — the caller treats the slot as not-live.
    public init(wireName: String) {
        switch wireName {
        case "ok": self = .ok
        case "noSlots": self = .noSlots
        case "pluginFailed": self = .pluginFailed
        case "replugFailed": self = .replugFailed
        case "backendUnavailable": self = .backendUnavailable
        case "invalidType": self = .invalidType
        case "invalidIndex": self = .invalidIndex
        default: self = .unknown
        }
    }

    /// A slot is LIVE (streams keep flowing) when the descriptor applied OK,
    /// or when a replug failed: the previous pad is left untouched and
    /// `appliedType` reports the type still in force. Every other code means
    /// the slot is not plugged.
    public var slotIsLive: Bool {
        self == .ok || self == .replugFailed
    }
}

/// Touchpad routing modes (descriptor `touchpadMode`; wire form is the string).
public enum TouchpadMode: UInt8, Sendable {
    case ds4 = 0
    case mouse = 1
    case off = 2

    /// The wire string (`"ds4"` / `"mouse"` / `"off"`).
    public var wireName: String {
        switch self {
        case .ds4: "ds4"
        case .mouse: "mouse"
        case .off: "off"
        }
    }

    /// Parse a wire mode string; unknown → `.off` (the server's default too).
    public init(wireName: String) {
        switch wireName {
        case "ds4": self = .ds4
        case "mouse": self = .mouse
        default: self = .off
        }
    }
}

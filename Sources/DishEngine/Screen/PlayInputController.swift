// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Unified Game Mode vs. Desktop Mode input & controller-virtual-mouse router
// for Protocol 7 Satellite (`0x0016` v7, `0x0019`–`0x0020`) and Moonlight
// (`0x0206`: keyboard, abs/rel mouse, buttons 1-5, V/H scroll, UTF-8 text).

import DishCore
import Foundation

/// Transport sink receiving translated input frames for the active Play session.
protocol PlayInputSink: AnyObject, Sendable {
    func sendKeyboard(_ packet: KeyboardPacket)
    func sendText(_ text: String)
    func sendPointerAbs(_ packet: PointerAbsPacket)
    func sendPointerRel(_ packet: PointerRelPacket)
    func sendScroll(vertical: Int16, horizontal: Int16, activeButtons: PointerButtonMask)
    func sendMouseButton(down: Bool, button: UInt8, activeButtons: PointerButtonMask)
    func sendSessionMode(_ mode: ScreenSessionMode)
    func sendClipboardText(_ text: String)
}

/// Satellite Protocol 7 transport sink bridging directly into `WifiConnection`.
final class SatellitePlayInputSink: PlayInputSink, Sendable {
    private let connection: WifiConnection
    private let textSeq = AtomicCounter()
    private let clipboardSeq = AtomicCounter()

    init(connection: WifiConnection) {
        self.connection = connection
    }

    func sendKeyboard(_ packet: KeyboardPacket) {
        connection.sendKeyboard(packet)
    }

    func sendText(_ text: String) {
        let seq = UInt16(truncatingIfNeeded: textSeq.incrementAndGet())
        connection.sendTextInput(seq: seq, text: text)
    }

    func sendPointerAbs(_ packet: PointerAbsPacket) {
        connection.sendPointerAbs(packet)
    }

    func sendPointerRel(_ packet: PointerRelPacket) {
        connection.sendPointerRel(packet)
    }

    func sendScroll(vertical: Int16, horizontal: Int16, activeButtons: PointerButtonMask) {
        connection.sendPointerRel(PointerRelPacket(
            dx: 0,
            dy: 0,
            buttons: activeButtons,
            flags: 0x04,
            wheelV: vertical,
            wheelH: horizontal,
            eventTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        ))
    }

    func sendMouseButton(down _: Bool, button _: UInt8, activeButtons: PointerButtonMask) {
        connection.sendPointerRel(PointerRelPacket(
            dx: 0,
            dy: 0,
            buttons: activeButtons,
            flags: 0x02,
            eventTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        ))
    }

    func sendSessionMode(_ mode: ScreenSessionMode) {
        connection.sendSessionMode(SessionModePacket(mode: mode, reason: .userOverride))
    }

    func sendClipboardText(_ text: String) {
        let transferId = UInt32(truncatingIfNeeded: clipboardSeq.incrementAndGet())
        for chunk in Protocol7Wire.encodeClipboardChunks(transferId: transferId, text: text) {
            connection.sendClipboardEncoded(chunk)
        }
    }
}

/// Moonlight ENet transport sink bridging directly into `MoonlightConnection`.
final class MoonlightPlayInputSink: PlayInputSink, Sendable {
    private let connection: MoonlightConnection

    init(connection: MoonlightConnection) {
        self.connection = connection
    }

    func sendKeyboard(_ packet: KeyboardPacket) {
        guard let vk = MacKeyCodeMap.win32VirtualKey(forHidUsage: packet.hidUsage) else { return }
        let down = packet.flags.contains(.keyDown)
        let mods = MacKeyCodeMap.moonlightModifiers(from: packet.modifiers)
        connection.sendControlPlaintext(MoonlightInput.keyboard(down: down, keyCode: vk, modifiers: mods))
    }

    func sendText(_ text: String) {
        connection.sendControlPlaintext(MoonlightInput.utf8Text(text))
    }

    func sendPointerAbs(_ packet: PointerAbsPacket) {
        let x = Int16(clamping: Int(packet.normX) / 2)
        let y = Int16(clamping: Int(packet.normY) / 2)
        connection.sendControlPlaintext(MoonlightInput.mouseMoveAbs(x: x, y: y, referenceWidth: 32767, referenceHeight: 32767))
    }

    func sendPointerRel(_ packet: PointerRelPacket) {
        if packet.dx != 0 || packet.dy != 0 {
            connection.sendControlPlaintext(MoonlightInput.mouseMoveRel(deltaX: packet.dx, deltaY: packet.dy))
        }
        if packet.wheelV != 0 {
            connection.sendControlPlaintext(MoonlightInput.mouseScroll(amount: packet.wheelV))
        }
        if packet.wheelH != 0 {
            connection.sendControlPlaintext(MoonlightInput.mouseHScroll(amount: packet.wheelH))
        }
    }

    func sendScroll(vertical: Int16, horizontal: Int16, activeButtons _: PointerButtonMask) {
        if vertical != 0 {
            connection.sendControlPlaintext(MoonlightInput.mouseScroll(amount: vertical))
        }
        if horizontal != 0 {
            connection.sendControlPlaintext(MoonlightInput.mouseHScroll(amount: horizontal))
        }
    }

    func sendMouseButton(down: Bool, button: UInt8, activeButtons _: PointerButtonMask) {
        connection.sendControlPlaintext(MoonlightInput.mouseButton(down: down, button: button))
    }

    func sendSessionMode(_: ScreenSessionMode) {}

    func sendClipboardText(_ text: String) {
        for chunk in Self.splitUtf8Chunks(text, maxBytes: MoonlightProtocol.maxUtf8TextBytes) {
            connection.sendControlPlaintext(MoonlightInput.utf8Text(chunk))
        }
    }

    /// Splits UTF-8 text strictly on Unicode scalar boundaries so multi-byte
    /// characters (CJK, emoji, accented Latin) are never truncated or dropped.
    static func splitUtf8Chunks(_ text: String, maxBytes: Int = MoonlightProtocol.maxUtf8TextBytes) -> [String] {
        guard maxBytes >= 4, !text.isEmpty else { return text.isEmpty ? [] : [text] }
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        for scalar in text.unicodeScalars {
            let scalarBytes = scalar.utf8.count
            if currentBytes + scalarBytes > maxBytes, !current.isEmpty {
                chunks.append(current)
                current = ""
                currentBytes = 0
            }
            current.unicodeScalars.append(scalar)
            currentBytes += scalarBytes
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}

/// Pure stateful tracker for `Hold Start 800 ms` controller chord toggling
/// between Game Mode and Desktop Mode without leaking Start to the PC (D-99).
package struct HoldStartModeChord: Equatable, Sendable {
    package static let holdThresholdMs: UInt64 = 800

    private var pressedSinceMs: UInt64?
    private var triggeredForCurrentHold = false

    package init() {}

    /// Evaluates Start button state at monotonic `nowMs`.
    /// Returns `true` exactly once when held continuously for >= 800 ms.
    package mutating func update(startPressed: Bool, nowMs: UInt64) -> Bool {
        guard startPressed else {
            pressedSinceMs = nil
            triggeredForCurrentHold = false
            return false
        }
        guard let since = pressedSinceMs else {
            pressedSinceMs = nowMs
            triggeredForCurrentHold = false
            return false
        }
        if !triggeredForCurrentHold, nowMs >= since, (nowMs &- since) >= Self.holdThresholdMs {
            triggeredForCurrentHold = true
            return true
        }
        return false
    }
}

/// Maps normalized view coordinates inside a Play window to 16-bit aspect-fit
/// video coordinates `[0...65535]`.
package enum PlayPointerGeometry {
    package static func mapToVideoNormalized(
        pointX: Double,
        pointY: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Int,
        videoHeight: Int
    ) -> (x: UInt16, y: UInt16)? {
        guard viewWidth > 0, viewHeight > 0, videoWidth > 0, videoHeight > 0 else { return nil }
        let videoAspect = Double(videoWidth) / Double(videoHeight)
        let viewAspect = viewWidth / viewHeight
        let rectX: Double
        let rectY: Double
        let rectW: Double
        let rectH: Double
        if videoAspect > viewAspect {
            rectW = viewWidth
            rectH = viewWidth / videoAspect
            rectX = 0
            rectY = (viewHeight - rectH) / 2.0
        } else {
            rectH = viewHeight
            rectW = viewHeight * videoAspect
            rectX = (viewWidth - rectW) / 2.0
            rectY = 0
        }
        guard rectW > 0, rectH > 0 else { return nil }
        let normX = min(max((pointX - rectX) / rectW, 0.0), 1.0)
        let normY = min(max((pointY - rectY) / rectH, 0.0), 1.0)
        return (
            x: UInt16(clamping: Int((normX * 65535.0).rounded())),
            y: UInt16(clamping: Int((normY * 65535.0).rounded()))
        )
    }

    /// Computes Controller Virtual Mouse cursor delta & scroll from a gamepad frame in Desktop Mode (D-99).
    package static func virtualMouseStep(
        rightStickX: Int16,
        rightStickY: Int16,
        leftStickX: Int16,
        leftStickY: Int16,
        deadzone: Int = 4000,
        cursorSpeed: Double = 14.0,
        scrollSpeed: Double = 24.0
    ) -> (dx: Int16, dy: Int16, scrollH: Int16, scrollV: Int16) {
        func axis(_ raw: Int16) -> Double {
            let val = Int(raw)
            guard abs(val) > deadzone else { return 0 }
            let scaled = Double(abs(val) - deadzone) / Double(32767 - deadzone)
            return copysign(scaled * scaled, Double(val))
        }
        let dx = Int16(clamping: Int((axis(rightStickX) * cursorSpeed).rounded()))
        let dy = Int16(clamping: Int((-axis(rightStickY) * cursorSpeed).rounded()))
        let scrollH = Int16(clamping: Int((axis(leftStickX) * scrollSpeed).rounded()))
        let scrollV = Int16(clamping: Int((axis(leftStickY) * scrollSpeed).rounded()))
        return (dx, dy, scrollH, scrollV)
    }
}

/// Reassembles multi-chunk inbound `0x001F MSG_CLIPBOARD` UTF-8 transfers (<= 64 KiB).
package struct ClipboardChunkAssembler: Sendable {
    private var activeTransferId: UInt32 = 0
    private var expectedTotal = 0
    private var chunks: [Int: Data] = [:]

    package init() {}

    package mutating func ingest(_ packet: ClipboardChunkPacket) -> String? {
        guard packet.chunkTotal > 0, Int(packet.chunkIdx) < Int(packet.chunkTotal) else { return nil }
        if packet.transferId != activeTransferId {
            activeTransferId = packet.transferId
            expectedTotal = Int(packet.chunkTotal)
            chunks.removeAll(keepingCapacity: true)
        }
        chunks[Int(packet.chunkIdx)] = packet.utf8Chunk
        guard chunks.count == expectedTotal else { return nil }
        var combined = Data()
        for idx in 0 ..< expectedTotal {
            if let slice = chunks[idx] {
                combined.append(slice)
            }
        }
        chunks.removeAll(keepingCapacity: true)
        expectedTotal = 0
        guard combined.count <= ProtocolConstants.clipboardMaxTotalBytes else { return nil }
        return String(data: combined, encoding: .utf8)
    }
}

/// Coordinates Game Mode vs. Desktop Mode input, Special Keys, pressed-key tracking
/// (`releaseAllKeys`), and opt-in Clipboard Sync for the active Play Window (D-99).
@MainActor
final class PlayInputRouter {
    private var sink: (any PlayInputSink)?
    private var pressedUsages: Set<UInt16> = []
    private var activeButtons: PointerButtonMask = []
    private var swapCommandControl = false
    private var keySeq: UInt16 = 0
    private var pointerSeq: UInt16 = 0

    func attach(sink: (any PlayInputSink)?, swapCommandControl: Bool) {
        if self.sink !== sink {
            releaseAllKeys()
        }
        self.sink = sink
        self.swapCommandControl = swapCommandControl
    }

    func setSwapCommandControl(_ swap: Bool) {
        swapCommandControl = swap
    }

    func handleKey(macKeyCode: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool) {
        guard let usage = MacKeyCodeMap.hidUsage(forMacKeyCode: macKeyCode, swapCmdCtrl: swapCommandControl) else {
            return
        }
        handleHidKey(usage: usage, down: down, modifiers: modifiers, isRepeat: isRepeat)
    }

    /// Sends a USB HID Usage Page 0x07 key event directly (used by Virtual Keyboard & macOS keycodes).
    func handleHidKey(usage: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool = false) {
        guard let sink else { return }
        var flags: KeyboardFlags = down ? .keyDown : []
        if isRepeat {
            flags.insert(.autoRepeat)
        }
        if down {
            pressedUsages.insert(usage)
        } else {
            pressedUsages.remove(usage)
        }
        keySeq &+= 1
        sink.sendKeyboard(KeyboardPacket(
            hidUsage: usage,
            flags: flags,
            modifiers: modifiers,
            seq: keySeq,
            eventTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        ))
    }

    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        sink?.sendText(text)
    }

    func sendSpecialChord(_ chord: SpecialKeyChord) {
        guard let sink else { return }
        let now = UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        for step in chord.steps {
            keySeq &+= 1
            sink.sendKeyboard(KeyboardPacket(
                hidUsage: step.hidUsage,
                flags: .keyDown,
                modifiers: step.modifiers,
                seq: keySeq,
                eventTimeUs: now
            ))
        }
        for step in chord.steps.reversed() {
            keySeq &+= 1
            sink.sendKeyboard(KeyboardPacket(
                hidUsage: step.hidUsage,
                flags: [],
                modifiers: [],
                seq: keySeq,
                eventTimeUs: now
            ))
        }
    }

    func handleAbsolutePointer(x: UInt16, y: UInt16, buttons: PointerButtonMask? = nil) {
        guard let sink else { return }
        if let buttons {
            activeButtons = buttons
        }
        pointerSeq &+= 1
        sink.sendPointerAbs(PointerAbsPacket(
            normX: x,
            normY: y,
            buttons: activeButtons,
            flags: 0x03,
            wheelV: 0,
            wheelH: 0,
            seq: pointerSeq,
            eventTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        ))
    }

    func handleMouseButton(button: UInt8, down: Bool) {
        guard let sink else { return }
        let bit = Self.buttonMask(for: button)
        if down {
            activeButtons.insert(bit)
        } else {
            activeButtons.remove(bit)
        }
        sink.sendMouseButton(down: down, button: button, activeButtons: activeButtons)
    }

    private static func buttonMask(for button: UInt8) -> PointerButtonMask {
        switch button {
        case 1: .left
        case 2: .middle
        case 3: .right
        case 4: .back
        case 5: .forward
        default: []
        }
    }

    private static func buttonNumber(for mask: PointerButtonMask) -> UInt8 {
        switch mask {
        case .left: 1
        case .middle: 2
        case .right: 3
        case .back: 4
        case .forward: 5
        default: 1
        }
    }

    func handleRelativePointer(dx: Int16, dy: Int16) {
        guard let sink, dx != 0 || dy != 0 else { return }
        sink.sendPointerRel(PointerRelPacket(
            dx: dx,
            dy: dy,
            buttons: activeButtons,
            flags: 0x01,
            wheelV: 0,
            wheelH: 0,
            eventTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        ))
    }

    func handleScroll(vertical: Int16, horizontal: Int16) {
        guard let sink, vertical != 0 || horizontal != 0 else { return }
        sink.sendScroll(vertical: vertical, horizontal: horizontal, activeButtons: activeButtons)
    }

    func sendSessionMode(_ mode: ScreenSessionMode) {
        sink?.sendSessionMode(mode)
    }

    func sendClipboardText(_ text: String) {
        sink?.sendClipboardText(text)
    }

    /// Releases every currently depressed key and mouse button (on resign key / overlay summon / disconnect).
    func releaseAllKeys() {
        guard let sink else {
            pressedUsages.removeAll()
            activeButtons = []
            return
        }
        let now = UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        if !pressedUsages.isEmpty {
            keySeq &+= 1
            sink.sendKeyboard(KeyboardPacket(
                hidUsage: 0,
                flags: .releaseAllKeys,
                modifiers: [],
                seq: keySeq,
                eventTimeUs: now
            ))
            for usage in pressedUsages {
                keySeq &+= 1
                sink.sendKeyboard(KeyboardPacket(hidUsage: usage, flags: [], modifiers: [], seq: keySeq, eventTimeUs: now))
            }
            pressedUsages.removeAll()
        }
        if !activeButtons.isEmpty {
            let ordered: [PointerButtonMask] = [.left, .middle, .right, .back, .forward]
            for bit in ordered {
                guard activeButtons.contains(bit) else { continue }
                activeButtons.remove(bit)
                sink.sendMouseButton(down: false, button: Self.buttonNumber(for: bit), activeButtons: activeButtons)
            }
            activeButtons = []
        }
    }
}

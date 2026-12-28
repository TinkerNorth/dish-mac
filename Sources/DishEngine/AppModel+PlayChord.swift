// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Play Gamepad Chord & Desktop Controller Virtual Mouse (D-99)

@MainActor
package extension AppModel {

    func syncPlayInputSink() {
        guard let cid = screen.playWindow.connectionId else {
            clearCachedPlayInputSink(swapCommandControl: false)
            return
        }
        let swap = cachedSwapCommandControl(for: cid)
        if ConnectionHub.isMoonlight(cid), let conn = moonlight.connections[cid] {
            attachCachedPlayInputSink(connectionId: cid, targetId: ObjectIdentifier(conn), swap: swap) {
                MoonlightPlayInputSink(connection: conn)
            }
        } else if let conn = wifi.connections[cid] {
            attachCachedPlayInputSink(connectionId: cid, targetId: ObjectIdentifier(conn), swap: swap) {
                SatellitePlayInputSink(connection: conn)
            }
        } else {
            clearCachedPlayInputSink(swapCommandControl: swap)
        }
    }

    /// In-memory lookup for `swapCommandControl` so mouse-move & keystroke events never hit `UserDefaults`.
    func cachedSwapCommandControl(for connectionId: String) -> Bool {
        if let cached = cachedSwapCommandControlByPc[connectionId] {
            return cached
        }
        let loaded = store.swapCommandControl(for: connectionId)
        cachedSwapCommandControlByPc[connectionId] = loaded
        return loaded
    }

    private func attachCachedPlayInputSink(
        connectionId: String,
        targetId: ObjectIdentifier,
        swap: Bool,
        makeSink: () -> any PlayInputSink
    ) {
        if cachedPlaySinkConnectionId == connectionId,
           cachedPlaySinkTargetId == targetId,
           cachedPlaySink != nil
        {
            playInputRouter.setSwapCommandControl(swap)
            return
        }
        let sink = makeSink()
        cachedPlaySinkConnectionId = connectionId
        cachedPlaySinkTargetId = targetId
        cachedPlaySink = sink
        playInputRouter.attach(sink: sink, swapCommandControl: swap)
    }

    private func clearCachedPlayInputSink(swapCommandControl: Bool) {
        guard cachedPlaySink != nil || cachedPlaySinkConnectionId != nil else { return }
        cachedPlaySinkConnectionId = nil
        cachedPlaySinkTargetId = nil
        cachedPlaySink = nil
        playInputRouter.attach(sink: nil, swapCommandControl: swapCommandControl)
    }

    func sendPlayKey(macKeyCode: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool) {
        syncPlayInputSink()
        playInputRouter.handleKey(macKeyCode: macKeyCode, down: down, modifiers: modifiers, isRepeat: isRepeat)
    }

    func sendPlaySpecialKey(_ chord: SpecialKeyChord) {
        syncPlayInputSink()
        playInputRouter.sendSpecialChord(chord)
    }

    func sendPlayPointerAbs(x: UInt16, y: UInt16) {
        syncPlayInputSink()
        playInputRouter.handleAbsolutePointer(x: x, y: y)
    }

    func sendPlayPointerRel(dx: Int16, dy: Int16) {
        syncPlayInputSink()
        playInputRouter.handleRelativePointer(dx: dx, dy: dy)
    }

    func sendPlayMouseButton(button: UInt8, down: Bool) {
        syncPlayInputSink()
        playInputRouter.handleMouseButton(button: button, down: down)
    }

    func sendPlayScroll(vertical: Int16, horizontal: Int16) {
        syncPlayInputSink()
        playInputRouter.handleScroll(vertical: vertical, horizontal: horizontal)
    }

    func releasePlayKeys() {
        playInputRouter.releaseAllKeys()
    }

    func sendPlayClipboardText(_ text: String) {
        syncPlayInputSink()
        playInputRouter.sendClipboardText(text)
    }

    func startPlayGamepadChordLoop() {
        guard playGamepadChordTask == nil else { return }
        playGamepadChordTask = Task { @MainActor [weak self] in
            var chord = HoldStartModeChord()
            var lastLeftClick = false
            var lastRightClick = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_333_333)
                guard !Task.isCancelled, let self else { return }
                guard screen.playWindow.isOpen else {
                    playGamepadChordTask = nil
                    return
                }
                pollPlayGamepadChord(
                    chord: &chord,
                    lastLeftClick: &lastLeftClick,
                    lastRightClick: &lastRightClick
                )
            }
        }
    }

    func stopPlayGamepadChordLoop() {
        playGamepadChordTask?.cancel()
        playGamepadChordTask = nil
    }

    private func pollPlayGamepadChord(
        chord: inout HoldStartModeChord,
        lastLeftClick: inout Bool,
        lastRightClick: inout Bool
    ) {
        guard let cid = screen.playWindow.connectionId,
              let padSlot = slots.first(where: { $0.isConnected && $0.boundConnectionId == cid }),
              let report = input.processor.latestInput(padSlot.id)?.filtered else { return }
        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
        if chord.update(startPressed: (report.buttons & 0x0010) != 0, nowMs: nowMs) {
            togglePlaySessionMode()
            input.applyRumble(deviceId: padSlot.id, strongMagnitude: 0x6000, weakMagnitude: 0x6000, durationMs: 25)
        }
        guard screen.playWindow.sessionMode == .desktop else {
            lastLeftClick = false
            lastRightClick = false
            return
        }
        applyDesktopVirtualMouse(report: report, lastLeftClick: &lastLeftClick, lastRightClick: &lastRightClick)
    }

    private func applyDesktopVirtualMouse(
        report: GamepadReport,
        lastLeftClick: inout Bool,
        lastRightClick: inout Bool
    ) {
        let step = PlayPointerGeometry.virtualMouseStep(
            rightStickX: report.rx,
            rightStickY: report.ry,
            leftStickX: report.lx,
            leftStickY: report.ly,
            cursorSpeed: 3.5,
            scrollSpeed: 6.0
        )
        if step.dx != 0 || step.dy != 0 {
            sendPlayPointerRel(dx: step.dx, dy: step.dy)
        }
        if step.scrollV != 0 || step.scrollH != 0 {
            sendPlayScroll(vertical: step.scrollV, horizontal: step.scrollH)
        }
        let leftDown = (report.buttons & 0x1000) != 0
        if leftDown != lastLeftClick {
            lastLeftClick = leftDown
            sendPlayMouseButton(button: 1, down: leftDown)
        }
        let rightDown = (report.buttons & 0x2000) != 0
        if rightDown != lastRightClick {
            lastRightClick = rightDown
            sendPlayMouseButton(button: 3, down: rightDown)
        }
    }
}

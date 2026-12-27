// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Play Gamepad Chord & Desktop Controller Virtual Mouse (D-99)

@MainActor
package extension AppModel {

    func startPlayGamepadChordLoop() {
        guard playGamepadChordTask == nil else { return }
        playGamepadChordTask = Task { @MainActor [weak self] in
            var chord = HoldStartModeChord()
            var lastLeftClick = false
            var lastRightClick = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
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
            leftStickY: report.ly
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

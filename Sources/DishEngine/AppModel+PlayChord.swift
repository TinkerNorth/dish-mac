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

    func sendPlayVirtualKey(hidUsage: UInt16, modifiers: HidModifierMask = []) {
        syncPlayInputSink()
        playInputRouter.handleHidKey(usage: hidUsage, down: true, modifiers: modifiers)
        playInputRouter.handleHidKey(usage: hidUsage, down: false, modifiers: [])
    }

    func sendPlayText(_ text: String) {
        syncPlayInputSink()
        playInputRouter.sendText(text)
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

    func setPlaySessionMode(_ mode: ScreenSessionMode) {
        guard let cid = screen.playWindow.connectionId else { return }
        if mode == .desktop {
            playPointerLocked = false
        }
        Task { @MainActor [weak self] in
            await self?.screen.setSessionMode(connectionId: cid, mode: mode)
            self?.syncPlayPadChordMode()
        }
    }

    func togglePlaySessionMode() {
        let next: ScreenSessionMode = screen.playWindow.sessionMode == .game ? .desktop : .game
        setPlaySessionMode(next)
        showPlayModeToast(next)
    }

    func setPlayPointerLocked(_ locked: Bool) {
        if playPointerLocked != locked {
            playPointerLocked = locked
        }
    }

    @discardableResult
    func togglePlayPointerLock() -> Bool {
        let next = !playPointerLocked
        playPointerLocked = next
        return next
    }

    func setScreenSoundMutedForMoonlight(_ muted: Bool, connectionId: String) {
        guard ConnectionHub.isMoonlight(connectionId) else { return }
        screen.setLocalSoundMuted(muted)
    }

    /// Wires zero-MainActor-poll chord & virtual-mouse callbacks once at startup (M-10).
    internal func configureDesktopVirtualMouseCallbacks() {
        desktopVirtualMouseDriver.setCallbacks(DesktopVirtualMouseDriver.Callbacks(
            onModeToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, screen.playWindow.isOpen else { return }
                    togglePlaySessionMode()
                    pulseActivePlayPadHaptic()
                }
            },
            onOverlayToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, screen.playWindow.isOpen else { return }
                    playOverlayToggleEvents.send(())
                }
            },
            onVirtualKeyboardToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, screen.playWindow.isOpen else { return }
                    playVirtualKeyboardToggleEvents.send(())
                }
            }
        ))
    }

    /// Pushes current Play Window active/mode/overlay state atomically into bound `PadFeed`s
    /// and `DesktopVirtualMouseDriver` via pure `resolveInputOwnership` (`LH-XPLAT-13`, `APP-EDGE-06`).
    func setPlayOverlayInteractionBlocked(_ blocked: Bool) {
        guard playOverlayInteractionBlocked != blocked else { return }
        playOverlayInteractionBlocked = blocked
        syncPlayPadChordMode()
    }

    func syncPlayPadChordMode() {
        syncPlayInputSink()
        let isOpen = screen.playWindow.isOpen
        let activeDeviceIds: Set<String> = if isOpen, let cid = screen.playWindow.connectionId {
            Set(slots.filter { $0.isConnected && $0.boundConnectionId == cid }.map(\.id))
        } else {
            []
        }
        let plan = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: isOpen,
            isPlayKeyWindow: isOpen,
            displaysAsleep: lifecycleState.displaysAsleep,
            sessionMode: screen.playWindow.sessionMode,
            overlayBlockingInput: playOverlayInteractionBlocked,
            hasPhysicalController: !activeDeviceIds.isEmpty
        ))
        let overlayPaused = plan.padFeedMode == .suppressedForUi
        let desktopMode = plan.padFeedMode == .playDesktopVirtualMouse
        let feeds = input.processor.setPlayChordMode(
            activeDeviceIds: activeDeviceIds,
            desktopMode: desktopMode,
            overlayPaused: overlayPaused,
            wakeRelay: isOpen ? desktopVirtualMouseDriver.wakeRelay : nil
        )
        desktopVirtualMouseDriver.configure(
            active: isOpen && !feeds.isEmpty,
            desktopMode: plan.desktopVirtualMouseEnabled,
            sink: cachedPlaySink,
            feeds: feeds
        )
        if plan.shouldFlushNeutralGamepad {
            input.processor.zeroAndSendAll()
        }
    }

    /// Surfaces a transient 1.5 s D-99 mode-switch toast (`Desktop mode` / `Game mode`).
    func showPlayModeToast(_ mode: ScreenSessionMode) {
        playModeToastTask?.cancel()
        playModeToastMode = mode
        playModeToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if playModeToastMode == mode {
                playModeToastMode = nil
            }
        }
    }

    private func pulseActivePlayPadHaptic() {
        guard let cid = screen.playWindow.connectionId,
              let padSlot = slots.first(where: { $0.isConnected && $0.boundConnectionId == cid }) else { return }
        input.applyRumble(deviceId: padSlot.id, strongMagnitude: 0x6000, weakMagnitude: 0x6000, durationMs: 25)
    }
}

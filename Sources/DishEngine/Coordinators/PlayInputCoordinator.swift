// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel

/// Layer-3 non-`@Observable` coordinator owning Play surface input routing,
/// Desktop Mode virtual mouse, gamepad overlay/mode chords, pointer lock, and
/// the 1.5 s mode-switch toast via injected `MainActorTicker` (D-99, M-10).
@MainActor
package final class PlayInputCoordinator {

    let playInputRouter = PlayInputRouter()
    let desktopVirtualMouseDriver = DesktopVirtualMouseDriver()

    private let runtime: EngineRuntime
    private let playSessionStore: PlaySessionStore
    private let controllersStore: ControllersStore
    private let streamSettings: StreamSettingsCoordinator

    private var cachedSinkConnectionId: String?
    private var cachedSinkTargetId: ObjectIdentifier?
    var cachedPlaySink: (any PlayInputSink)?
    var playOverlayInteractionBlocked = false
    private var modeToastHandle: (any TickerHandle)?

    var displaysAsleepProvider: () -> Bool = { false }
    var onOverlayToggle: () -> Void = {}
    var onVirtualKeyboardToggle: () -> Void = {}

    init(
        runtime: EngineRuntime,
        playSessionStore: PlaySessionStore,
        controllersStore: ControllersStore,
        streamSettings: StreamSettingsCoordinator
    ) {
        self.runtime = runtime
        self.playSessionStore = playSessionStore
        self.controllersStore = controllersStore
        self.streamSettings = streamSettings
    }

    package func handleInput(_ event: PlayInputEvent) {
        switch event {
        case let .key(macKeyCode, down, modifiers, isRepeat):
            sendPlayKey(macKeyCode: macKeyCode, down: down, modifiers: modifiers, isRepeat: isRepeat)
        case let .virtualKey(hidUsage, modifiers):
            sendPlayVirtualKey(hidUsage: hidUsage, modifiers: modifiers)
        case let .text(text):
            sendPlayText(text)
        case let .specialKey(chord):
            sendPlaySpecialKey(chord)
        case let .pointerAbs(x, y):
            sendPlayPointerAbs(x: x, y: y)
        case let .pointerRel(dx, dy):
            sendPlayPointerRel(dx: dx, dy: dy)
        case let .mouseButton(button, down):
            sendPlayMouseButton(button: button, down: down)
        case let .scroll(vertical, horizontal):
            sendPlayScroll(vertical: vertical, horizontal: horizontal)
        case .releaseKeys:
            releasePlayKeys()
        case let .clipboardText(text):
            sendPlayClipboardText(text)
        case let .setPointerLocked(locked):
            setPlayPointerLocked(locked)
        case .togglePointerLock:
            _ = togglePlayPointerLock()
        }
    }

    package func syncPlayInputSink() {
        guard let cid = runtime.screen.playWindow.connectionId else {
            clearCachedSink(swapCommandControl: false)
            return
        }
        let swap = streamSettings.swapCommandControl(for: cid)
        if ConnectionHub.isMoonlight(cid), let conn = runtime.moonlight.connections[cid] {
            attachCachedSink(connectionId: cid, targetId: ObjectIdentifier(conn), swap: swap) {
                MoonlightPlayInputSink(connection: conn)
            }
        } else if let conn = runtime.wifi.connections[cid] {
            attachCachedSink(connectionId: cid, targetId: ObjectIdentifier(conn), swap: swap) {
                SatellitePlayInputSink(connection: conn)
            }
        } else {
            clearCachedSink(swapCommandControl: swap)
        }
    }

    package func sendPlayKey(macKeyCode: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool) {
        syncPlayInputSink()
        playInputRouter.handleKey(macKeyCode: macKeyCode, down: down, modifiers: modifiers, isRepeat: isRepeat)
    }

    package func sendPlayVirtualKey(hidUsage: UInt16, modifiers: HidModifierMask = []) {
        syncPlayInputSink()
        playInputRouter.handleHidKey(usage: hidUsage, down: true, modifiers: modifiers)
        playInputRouter.handleHidKey(usage: hidUsage, down: false, modifiers: [])
    }

    package func sendPlayText(_ text: String) {
        syncPlayInputSink()
        playInputRouter.sendText(text)
    }

    package func sendPlaySpecialKey(_ chord: SpecialKeyChord) {
        syncPlayInputSink()
        playInputRouter.sendSpecialChord(chord)
    }

    package func sendPlayPointerAbs(x: UInt16, y: UInt16) {
        syncPlayInputSink()
        playInputRouter.handleAbsolutePointer(x: x, y: y)
    }

    package func sendPlayPointerRel(dx: Int16, dy: Int16) {
        syncPlayInputSink()
        playInputRouter.handleRelativePointer(dx: dx, dy: dy)
    }

    package func sendPlayMouseButton(button: UInt8, down: Bool) {
        syncPlayInputSink()
        playInputRouter.handleMouseButton(button: button, down: down)
    }

    package func sendPlayScroll(vertical: Int16, horizontal: Int16) {
        syncPlayInputSink()
        playInputRouter.handleScroll(vertical: vertical, horizontal: horizontal)
    }

    package func releasePlayKeys() {
        playInputRouter.releaseAllKeys()
    }

    package func sendPlayClipboardText(_ text: String) {
        syncPlayInputSink()
        playInputRouter.sendClipboardText(text)
    }

    package func setPlaySessionMode(_ mode: ScreenSessionMode) {
        guard let cid = runtime.screen.playWindow.connectionId else { return }
        if mode == .desktop {
            playSessionStore.overlay.pointerLocked = false
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.setSessionMode(connectionId: cid, mode: mode)
            self?.syncPlayPadChordMode()
        }
    }

    package func togglePlaySessionMode() {
        let next: ScreenSessionMode = runtime.screen.playWindow.sessionMode == .game ? .desktop : .game
        setPlaySessionMode(next)
        showPlayModeToast(next)
    }

    package func setPlayPointerLocked(_ locked: Bool) {
        if playSessionStore.overlay.pointerLocked != locked {
            playSessionStore.overlay.pointerLocked = locked
        }
    }

    @discardableResult
    package func togglePlayPointerLock() -> Bool {
        let next = !playSessionStore.overlay.pointerLocked
        playSessionStore.overlay.pointerLocked = next
        return next
    }

    package func setPlayOverlayInteractionBlocked(_ blocked: Bool) {
        guard playOverlayInteractionBlocked != blocked else { return }
        playOverlayInteractionBlocked = blocked
        syncPlayPadChordMode()
    }

    func configureDesktopVirtualMouseCallbacks() {
        desktopVirtualMouseDriver.setCallbacks(DesktopVirtualMouseDriver.Callbacks(
            onModeToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, runtime.screen.playWindow.isOpen else { return }
                    togglePlaySessionMode()
                    pulseActivePlayPadHaptic()
                }
            },
            onOverlayToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, runtime.screen.playWindow.isOpen else { return }
                    onOverlayToggle()
                }
            },
            onVirtualKeyboardToggle: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, runtime.screen.playWindow.isOpen else { return }
                    onVirtualKeyboardToggle()
                }
            }
        ))
    }

    package func syncPlayPadChordMode() {
        syncPlayInputSink()
        let isOpen = runtime.screen.playWindow.isOpen
        let activeDeviceIds: Set<String> = if isOpen, let cid = runtime.screen.playWindow.connectionId {
            Set(controllersStore.slots.filter { $0.isConnected && $0.boundConnectionId == cid }.map(\.id))
        } else {
            []
        }
        let plan = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: isOpen,
            isPlayKeyWindow: isOpen,
            displaysAsleep: displaysAsleepProvider(),
            sessionMode: runtime.screen.playWindow.sessionMode,
            overlayBlockingInput: playOverlayInteractionBlocked,
            hasPhysicalController: !activeDeviceIds.isEmpty
        ))
        let feeds = runtime.input.processor.setPlayChordMode(
            activeDeviceIds: activeDeviceIds,
            desktopMode: plan.padFeedMode == .playDesktopVirtualMouse,
            overlayPaused: plan.padFeedMode == .suppressedForUi,
            wakeRelay: isOpen ? desktopVirtualMouseDriver.wakeRelay : nil
        )
        desktopVirtualMouseDriver.configure(
            active: isOpen && !feeds.isEmpty,
            desktopMode: plan.desktopVirtualMouseEnabled,
            sink: cachedPlaySink,
            feeds: feeds
        )
        if plan.shouldFlushNeutralGamepad {
            runtime.input.processor.zeroAndSendAll()
        }
    }

    package func showPlayModeToast(_ mode: ScreenSessionMode) {
        modeToastHandle?.cancel()
        playSessionStore.overlay.modeToastMode = mode
        modeToastHandle = runtime.ticker.scheduleOnce(after: 1.5) { [weak self] in
            guard let self else { return }
            if playSessionStore.overlay.modeToastMode == mode {
                playSessionStore.overlay.modeToastMode = nil
            }
            modeToastHandle = nil
        }
    }

    func stop() {
        modeToastHandle?.cancel()
        modeToastHandle = nil
        desktopVirtualMouseDriver.stop()
    }

    private func attachCachedSink(
        connectionId: String,
        targetId: ObjectIdentifier,
        swap: Bool,
        makeSink: () -> any PlayInputSink
    ) {
        if cachedSinkConnectionId == connectionId, cachedSinkTargetId == targetId, cachedPlaySink != nil {
            playInputRouter.setSwapCommandControl(swap)
            return
        }
        let sink = makeSink()
        cachedSinkConnectionId = connectionId
        cachedSinkTargetId = targetId
        cachedPlaySink = sink
        playInputRouter.attach(sink: sink, swapCommandControl: swap)
    }

    private func clearCachedSink(swapCommandControl: Bool) {
        guard cachedPlaySink != nil || cachedSinkConnectionId != nil else { return }
        cachedSinkConnectionId = nil
        cachedSinkTargetId = nil
        cachedPlaySink = nil
        playInputRouter.attach(sink: nil, swapCommandControl: swapCommandControl)
    }

    private func pulseActivePlayPadHaptic() {
        guard let cid = runtime.screen.playWindow.connectionId,
              let padSlot = controllersStore.slots.first(where: { $0.isConnected && $0.boundConnectionId == cid }) else
        {
            return
        }
        runtime.input.applyRumble(deviceId: padSlot.id, strongMagnitude: 0x6000, weakMagnitude: 0x6000, durationMs: 25)
    }
}

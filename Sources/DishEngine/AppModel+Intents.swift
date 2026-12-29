// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// What the app asks of the model: the satellites and the slots. The
/// Moonlight intents live beside the Moonlight wiring.
package extension AppModel {
    func clearFailure() {
        lastFailure = nil
    }

    /// A satellite's session ends; a Moonlight host's stops while its pads
    /// stay claimed.
    func disconnect(_ id: String) {
        if ConnectionHub.isMoonlight(id) {
            moonlight.disconnect(hostId: id)
        } else {
            wifi.disconnect(id: id)
        }
    }

    func connect(_ server: DiscoveredServer) {
        wifi.connect(to: server)
    }

    /// False when `input` is not a usable IPv4 address.
    @discardableResult
    func connectManual(_ input: String) -> Bool {
        guard let server = DiscoveredServer.manual(from: input) else { return false }
        wifi.connect(to: server)
        return true
    }

    /// Every trace of a connection goes, its bindings first, the ones
    /// remembered for an absent pad with them.
    func forget(_ id: String) {
        hub.forgetBindings(of: id)
        clearForgottenBinding(id)
        playLibraryApps.removeValue(forKey: id)
        libraryEtags.removeValue(forKey: id)
        selectedPlayDestinations.removeValue(forKey: id)
        let metadataStore = libraryMetadataStore
        Task { await metadataStore.remove(connectionId: id) }
        onHostForgotten?(id)
        if ConnectionHub.isMoonlight(id) {
            moonlight.forget(hostId: id)
        } else {
            let stopDelta = screen.stopDeltaForForget(connectionId: id)
            wifi.forget(id: id, stopScreenDelta: stopDelta)
        }
    }

    /// Both browses at once: the satellites' beacon and mDNS, and the Moonlight
    /// hosts' mDNS. The user asked, so the prompt it raises needs no more explaining.
    func startScan() {
        markLocalNetworkPrimed()
        wifi.startDiscovery()
        moonlight.startDiscovery()
        syncForegroundDiscovery()
    }

    /// The bound pad's detected capabilities, with its audio route folded
    /// in, become the descriptor's claims, and its family picks the catalog
    /// type it is emulated as.
    func bind(slotId: String, connectionId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        let pad = input.slot(id: resolvedId)
        let capabilities = (pad?.capabilities ?? .none).withAudio(audio.routes.state[resolvedId]?.function)
        if hub.bind(slotId: resolvedId, connectionId: connectionId, capabilities: capabilities, family: pad?.family ?? .other) {
            bindingFacts.rejected[resolvedId] = nil
        }
    }

    func undoUnbindAndBind(slotId: String, connectionId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        bind(slotId: resolvedId, connectionId: connectionId)
        if setupFacts == nil, bindingDraftAppearDepth > 0,
           let draft = bindingFacts.draft, resolveCurrentSlotId(draft.slotId) == resolvedId
        {
            resetBindingDraft(slotId: resolvedId, allowPreselect: false)
        }
    }

    func unbind(slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        removeBinding(slotId: resolvedId)
        clearUnboundDraft(slotId: resolvedId)
    }

    /// Cancelling an Apply can also remove a binding, keeping the draft editable.
    internal func removeBinding(slotId: String) {
        hub.unbind(slotId: slotId)
        refreshOfflineSlots()
    }

    /// Forget a remembered offline controller's binding, switches, and dead zones.
    func forgetController(slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        unbind(slotId: resolvedId)
        slotPreferences.forget(resolvedId)
        deadzonePreferences.reset(resolvedId)
        audio.mutes.setMuted(false, for: resolvedId)
        refreshOfflineSlots()
    }

    /// Flip one of a controller's own switches; the global one in Settings
    /// still outranks it. Also synchronizes any open controller draft (outside
    /// setup) so a subsequent Bind/Apply never reverts immediate M-2 toggles.
    func setSlotSwitch(_ feature: SlotSwitch, on: Bool, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        switch feature {
        case .motion: slotPreferences.setMotion(on, for: resolvedId)
        case .rumble: slotPreferences.setRumble(on, for: resolvedId)
        case .touchpad: slotPreferences.setTouchpad(on, for: resolvedId)
        case .lightbar: slotPreferences.setLightbar(on, for: resolvedId)
        case .mic:
            slotPreferences.setMic(on, for: resolvedId)
            if on {
                audio.requestMicrophoneLeave()
            }
        case .speaker: slotPreferences.setSpeaker(on, for: resolvedId)
        }
        syncImmediateSwitchesToDraft(slotId: resolvedId)
    }

    /// Per-controller Light bar mode (Follow game / Off), persisted per slot.
    func setSlotLightbarMode(_ mode: LightbarMode, slotId: String) {
        setSlotSwitch(.lightbar, on: mode == .followGame, slotId: slotId)
    }

    /// The touchpad's pick: the pad render, the host's mouse, or off. A
    /// pick that changes the session's desire re-PUTs the session.
    func setTouchpadPick(_ pick: TouchpadPick, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        slotPreferences.setTouchpadPick(pick, for: resolvedId)
        syncImmediateSwitchesToDraft(slotId: resolvedId)
    }

    /// Mute or unmute one controller's microphone; muted sends nothing.
    func setMicMuted(_ muted: Bool, slotId: String) {
        audio.mutes.setMuted(muted, for: resolveCurrentSlotId(slotId))
    }

    /// The header chip's click: every live microphone mutes together, every
    /// muted one comes back together.
    func toggleAllMics() {
        audio.toggleAllMics()
    }

    /// Emulate the bound pad as `type`, or as its own family again for nil.
    func setEmulatedType(slotId: String, type: Int?) {
        let resolvedId = resolveCurrentSlotId(slotId)
        let pad = input.slot(id: resolvedId)
        if let cid = hub.bindings[resolvedId] {
            let key = SlotKey(connectionId: cid, slotId: resolvedId)
            if let type {
                lastUsedEmulateTypes[key] = type
            } else {
                lastUsedEmulateTypes.removeValue(forKey: key)
            }
        }
        hub.setEmulatedType(slotId: resolvedId, type: type, family: pad?.family ?? .other)
    }

    private func syncImmediateSwitchesToDraft(slotId: String) {
        guard setupFacts == nil, let draft = bindingFacts.draft, resolveCurrentSlotId(draft.slotId) == slotId else { return }
        let switches = slotPreferences.preferences(for: slotId)
        bindingFacts.draft = draft.syncingSwitches(
            motion: switches.motion,
            rumble: switches.rumble,
            touchpad: switches.touchpad,
            mic: switches.mic,
            speaker: switches.speaker
        )
        refreshCandidate(slots: slots)
    }
}

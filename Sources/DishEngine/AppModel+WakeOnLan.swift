// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Wake-on-LAN (`Wake PC` / Wake-and-Play 35 s poll / `Put PC to sleep`),
// per-PC Stream Quick Settings, MAC/Protocol preferences, and Desktop Mode
// opt-in clipboard & Cmd<->Ctrl intents (D-98, D-99, D-101).

import DishCore
import Foundation

package extension AppModel {

    // MARK: - Wake-on-LAN & Power (D-101)

    /// Sends Wake-on-LAN magic packets to a PC with a learned or user-entered MAC
    /// and polls for up to 35 s at 1 Hz until the PC comes online, optionally
    /// launching `pendingAppId` immediately on wake without recursing (MAC-P0-2).
    func wakePc(connectionId: String, thenPlayAppId pendingAppId: String? = nil) {
        guard let summary = connections.first(where: { $0.id == connectionId }),
              let mac = normalizeMacAddress(summary.macAddress ?? store.macAddress(for: connectionId)) else
        {
            return
        }
        if let pendingAppId {
            pendingWakeAppByConnection[connectionId] = pendingAppId
        }
        if wakingConnectionIds.contains(connectionId), wakeTasks[connectionId] != nil {
            return
        }
        wakeFailedConnectionIds.remove(connectionId)
        wakingConnectionIds.insert(connectionId)
        _ = WakeOnLan.send(macAddress: mac, ipAddress: summary.address)

        wakeTasks[connectionId]?.cancel()
        wakeTasks[connectionId] = Task { @MainActor [weak self] in
            guard let self else { return }
            let woke = await pollUntilAwake(connectionId: connectionId, address: summary.address, isMoonlight: summary.kind == .moonlight)
            wakingConnectionIds.remove(connectionId)
            wakeTasks.removeValue(forKey: connectionId)
            let queuedAppId = pendingWakeAppByConnection.removeValue(forKey: connectionId)
            guard !Task.isCancelled else { return }
            if woke {
                await completeWake(connectionId: connectionId, isMoonlight: summary.kind == .moonlight, appId: queuedAppId)
            } else {
                wakeFailedConnectionIds.insert(connectionId)
            }
        }
    }

    private func completeWake(connectionId: String, isMoonlight: Bool, appId: String?) async {
        if isMoonlight {
            moonlight.clearUserDisconnected(connectionId)
            await moonlight.refreshHostOnWake(connectionId)
            if let appId {
                launchPlayAppNow(connectionId: connectionId, appId: appId)
            } else {
                reconnect(connectionId)
            }
            return
        }
        reconnect(connectionId)
        guard let appId else { return }
        await awaitSatelliteReadyForPlay(connectionId: connectionId, timeoutSeconds: 10.0)
        launchPlayAppNow(connectionId: connectionId, appId: appId)
    }

    private func awaitSatelliteReadyForPlay(connectionId: String, timeoutSeconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline, !Task.isCancelled {
            if let conn = wifi.connections[connectionId] {
                if conn.state == .live {
                    return
                }
                if conn.state == .stale {
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// Sends `POST /api/host/sleep` to a Protocol 7 Satellite that allows remote sleep.
    func sleepPc(connectionId: String) {
        guard !ConnectionHub.isMoonlight(connectionId) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await screen.restGateway.sleepHost(for: connectionId)
        }
    }

    /// Saves or clears a manual/learned MAC address for Wake-on-LAN.
    func setMacAddress(_ mac: String?, for connectionId: String) {
        store.setMacAddress(mac, for: connectionId)
        hub.rebuild()
    }

    /// Persists the user's quiet protocol preference (`Connection Detail › Advanced`).
    func setPreferredProtocol(_ proto: HostProtocolKind?, for connectionId: String) {
        store.setPreferredProtocol(proto, for: connectionId)
        hub.rebuild()
    }

    // MARK: - D-103 3-Tier Stream Settings Cascade (`Global -> Per-PC -> Per-Game -> Live`)

    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        _ = streamOverridesRevision
        return store.pcStreamOverride(for: connectionId)
    }

    func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String) {
        store.setPcStreamOverride(override, for: connectionId)
        streamOverridesRevision &+= 1
        if screen.playWindow.connectionId == connectionId {
            let resolved = resolvedStreamSettings(for: connectionId, appId: screen.playWindow.appId)
            Task { @MainActor [weak self] in
                await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: resolved)
            }
        }
    }

    func resetPcStreamOverride(for connectionId: String) {
        setPcStreamOverride(StreamSettingsOverride(), for: connectionId)
    }

    func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride {
        _ = streamOverridesRevision
        return store.appStreamOverride(for: connectionId, appId: appId)
    }

    func appStreamOverrides(for connectionId: String) -> [String: StreamSettingsOverride] {
        _ = streamOverridesRevision
        return store.appStreamOverrides(for: connectionId)
    }

    func setAppStreamOverride(_ override: StreamSettingsOverride, for connectionId: String, appId: String) {
        store.setAppStreamOverride(override, for: connectionId, appId: appId)
        streamOverridesRevision &+= 1
        if screen.playWindow.connectionId == connectionId, screen.playWindow.appId == appId {
            let resolved = resolvedStreamSettings(for: connectionId, appId: appId)
            Task { @MainActor [weak self] in
                await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: resolved)
            }
        }
    }

    func resetAppStreamOverride(for connectionId: String, appId: String) {
        setAppStreamOverride(StreamSettingsOverride(), for: connectionId, appId: appId)
    }

    func resolvedStreamSettings(for connectionId: String, appId: String? = nil) -> StreamQuickSettings {
        _ = streamOverridesRevision
        return screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
    }

    /// Live mid-stream edits in the Play Command Overlay (`This session` scope only — never overwrites saved profiles).
    func applyLiveStreamSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: settings)
        }
    }

    /// Reverts the live session back to the saved `Global -> Per-PC -> Per-Game` profile.
    func resetLiveStreamSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        applyLiveStreamSettings(saved, for: connectionId)
    }

    /// Reverts ONLY the live Video stream settings back to the saved cascade (`D-110`).
    func resetLiveVideoSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        var next = screen.playWindow.quickSettings
        next.videoSettings = saved.videoSettings
        applyLiveStreamSettings(next, for: connectionId)
    }

    /// Reverts ONLY the live Audio stream settings back to the saved cascade (`D-110`).
    func resetLiveAudioSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        var next = screen.playWindow.quickSettings
        next.audioSettings = saved.audioSettings
        applyLiveStreamSettings(next, for: connectionId)
    }

    /// Promotes ONLY the 9 live Video knobs into the Per-Game override (`D-110`: preserves Audio overrides).
    func saveLiveVideoSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalStreamPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        let full = StreamSettingsOverride.diff(from: parent, to: settings)
        let existing = store.appStreamOverride(for: connectionId, appId: appId)
        store.setAppStreamOverride(existing.replacingVideo(from: full), for: connectionId, appId: appId)
        streamOverridesRevision &+= 1
    }

    /// Promotes ONLY the 9 live Video knobs into the Per-PC override (`D-110`: preserves Audio overrides).
    func saveLiveVideoSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        let full = StreamSettingsOverride.diff(from: globalStreamPreferences.state, to: settings)
        let existing = store.pcStreamOverride(for: connectionId)
        store.setPcStreamOverride(existing.replacingVideo(from: full), for: connectionId)
        streamOverridesRevision &+= 1
    }

    /// Promotes ONLY the live Audio knobs into the Per-Game override (`D-110`: preserves Video overrides).
    func saveLiveAudioSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalStreamPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        let full = StreamSettingsOverride.diff(from: parent, to: settings)
        let existing = store.appStreamOverride(for: connectionId, appId: appId)
        store.setAppStreamOverride(existing.replacingAudio(from: full), for: connectionId, appId: appId)
        streamOverridesRevision &+= 1
    }

    /// Promotes ONLY the live Audio knobs into the Per-PC override (`D-110`: preserves Video overrides).
    func saveLiveAudioSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        let full = StreamSettingsOverride.diff(from: globalStreamPreferences.state, to: settings)
        let existing = store.pcStreamOverride(for: connectionId)
        store.setPcStreamOverride(existing.replacingAudio(from: full), for: connectionId)
        streamOverridesRevision &+= 1
    }

    /// Promotes the active live session's settings into the Per-Game override (`Save for this game`).
    func saveLiveSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalStreamPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        let override = StreamSettingsOverride.diff(from: parent, to: settings)
        store.setAppStreamOverride(override, for: connectionId, appId: appId)
        streamOverridesRevision &+= 1
    }

    /// Promotes the active live session's settings into the Per-PC override (`Save for this PC`).
    func saveLiveSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        let override = StreamSettingsOverride.diff(from: globalStreamPreferences.state, to: settings)
        store.setPcStreamOverride(override, for: connectionId)
        streamOverridesRevision &+= 1
    }

    func quickSettings(for connectionId: String) -> StreamQuickSettings {
        resolvedStreamSettings(for: connectionId, appId: nil)
    }

    func updateQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        let override = StreamSettingsOverride.diff(from: globalStreamPreferences.state, to: settings)
        store.setPcStreamOverride(override, for: connectionId)
        streamOverridesRevision &+= 1
        Task { @MainActor [weak self] in
            await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: settings)
        }
    }

    func resetQuickSettings(for connectionId: String) {
        resetPcStreamOverride(for: connectionId)
    }

    // MARK: - Desktop Mode Preferences (D-99)

    func clipboardSyncEnabled(for connectionId: String) -> Bool {
        store.clipboardSyncEnabled(for: connectionId)
    }

    func setClipboardSyncEnabled(_ enabled: Bool, for connectionId: String) {
        store.setClipboardSyncEnabled(enabled, for: connectionId)
        if screen.playWindow.connectionId == connectionId {
            screen.playWindow.clipboardSyncEnabled = enabled
        }
    }

    func swapCommandControl(for connectionId: String) -> Bool {
        cachedSwapCommandControl(for: connectionId)
    }

    func setSwapCommandControl(_ swap: Bool, for connectionId: String) {
        store.setSwapCommandControl(swap, for: connectionId)
        cachedSwapCommandControlByPc[connectionId] = swap
        playInputRouter.setSwapCommandControl(swap)
        if screen.playWindow.connectionId == connectionId {
            screen.playWindow.swapCommandControl = swap
        }
    }

    // MARK: - Private 35 s Wake Polling

    private func pollUntilAwake(connectionId: String, address: String, isMoonlight: Bool) async -> Bool {
        for _ in 0 ..< 35 {
            if Task.isCancelled {
                return false
            }
            if let current = connections.first(where: { $0.id == connectionId }),
               current.live == .connected || current.live == .ready
            {
                return true
            }
            if isMoonlight {
                let endpoint = moonlight.hostFor(connectionId)?.endpoint ?? MoonlightEndpoint(address: address)
                if await moonlight.plainServerInfo(endpoint) != nil {
                    return true
                }
            } else if !address.isEmpty {
                let port = wifi.connections[connectionId]?.server.httpPort ?? CustomConnectionAddressParser.defaultSatelliteControlPort
                if await wifi.isSatelliteReachable(host: address, controlPort: port) {
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }
}

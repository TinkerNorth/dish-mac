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
    /// launching `pendingAppId` immediately on wake.
    func wakePc(connectionId: String, thenPlayAppId pendingAppId: String? = nil) {
        guard let summary = connections.first(where: { $0.id == connectionId }),
              let mac = normalizeMacAddress(summary.macAddress ?? store.macAddress(for: connectionId)) else
        {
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
            guard !Task.isCancelled else { return }
            if woke {
                reconnect(connectionId)
                if let appId = pendingAppId {
                    playApp(connectionId: connectionId, appId: appId)
                }
            } else {
                wakeFailedConnectionIds.insert(connectionId)
            }
        }
    }

    /// Sends `POST /api/host/sleep` to a Protocol 7 Satellite that allows remote sleep.
    func sleepPc(connectionId: String) {
        guard !ConnectionHub.isMoonlight(connectionId) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await wifi.sleepHost(for: connectionId)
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

    // MARK: - 6-Control Stream Quick Settings (D-101)

    func quickSettings(for connectionId: String) -> StreamQuickSettings {
        store.quickSettings(for: connectionId)
    }

    func updateQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        store.setQuickSettings(settings, for: connectionId)
        Task { @MainActor [weak self] in
            await self?.screen.applyQuickSettings(connectionId: connectionId, settings: settings)
        }
    }

    func resetQuickSettings(for connectionId: String) {
        updateQuickSettings(StreamQuickSettings(), for: connectionId)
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
        store.swapCommandControl(for: connectionId)
    }

    func setSwapCommandControl(_ swap: Bool, for connectionId: String) {
        store.setSwapCommandControl(swap, for: connectionId)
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

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns D-103 3-tier stream settings resolution (`Global -> Per-PC -> Per-Game`),
/// transient `This session` live overrides, session mode overrides (`Game`/`Desktop`),
/// and live Fast Path 1/2/3 reconfiguration for Satellite and Moonlight.
@MainActor
package final class StreamSettingsReconfigurator {

    package var sessionModeOverrides: [String: ScreenSessionMode] = [:]
    package var liveSessionQuickSettings: StreamQuickSettings?
    package var liveReconfigureState: StreamLiveReconfigureState = .idle
    package var liveReconfigureHelperNote: String?

    private let restGateway: any ScreenRestGateway
    private let grants: any ScreenGrantRepository

    package init(restGateway: any ScreenRestGateway, grants: any ScreenGrantRepository) {
        self.restGateway = restGateway
        self.grants = grants
    }

    package func resolvedStreamSettings(
        connectionId id: String,
        appId: String?,
        global: StreamQuickSettings
    ) -> StreamQuickSettings {
        let pcOverride = grants.pcStreamOverride(for: id)
        let appOverride = appId.map { grants.appStreamOverride(for: id, appId: $0) } ?? StreamSettingsOverride()
        return StreamSettingsCascade.resolve(global: global, pc: pcOverride, app: appOverride)
    }

    package func hasPersistedAudioOverride(connectionId id: String, appId: String?) -> Bool {
        if grants.pcStreamOverride(for: id).hasAudioOverride {
            return true
        }
        if let appId, grants.appStreamOverride(for: id, appId: appId).hasAudioOverride {
            return true
        }
        return false
    }

    package func persistPcSettings(_ settings: StreamQuickSettings, global: StreamQuickSettings, for id: String) {
        grants.setPcStreamOverride(StreamSettingsOverride.diff(from: global, to: settings), for: id)
    }

    package func resetLiveState(for settings: StreamQuickSettings?) {
        liveSessionQuickSettings = settings
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
    }

    package func applyResolvedSessionModeOverride(_ mode: StreamSessionModePreference, for id: String) {
        switch mode {
        case .auto:
            sessionModeOverrides.removeValue(forKey: id)
        case .game:
            sessionModeOverrides[id] = .game
        case .desktop:
            sessionModeOverrides[id] = .desktop
        }
    }

    package func applyLiveSessionModeChange(
        connectionId id: String,
        mode: StreamSessionModePreference,
        isDesktop: Bool,
        sendModePacket: ((SessionModePacket) -> Void)?
    ) -> ScreenSessionMode {
        if mode == .auto {
            sessionModeOverrides.removeValue(forKey: id)
            return isDesktop ? .desktop : .game
        }
        let targetMode: ScreenSessionMode = mode == .desktop ? .desktop : .game
        sessionModeOverrides[id] = targetMode
        sendModePacket?(SessionModePacket(mode: targetMode, reason: .userOverride))
        return targetMode
    }

    package func reconfigureState(for path: StreamLiveReconfigurePath) -> StreamLiveReconfigureState {
        switch path {
        case .none, .fastPath1Atomic: .idle
        case .fastPath2InPlace: .applying
        case .fastPath3Reconnect: .switching
        }
    }

    package func tryPatchMultiStreamQuickSettings(
        connectionId id: String,
        isMultiStreamEnabled: Bool,
        streamId: UInt32?,
        sessionMode: String?,
        wire: StreamQuickSettingsWire
    ) async -> MultiStreamReply? {
        guard isMultiStreamEnabled,
              let streamId,
              let patchReply = await restGateway.patchScreenStream(
                  for: id,
                  streamId: streamId,
                  request: PatchStreamRequest(sessionMode: sessionMode, quickSettings: wire)
              ),
              patchReply.ok else
        {
            return nil
        }
        return patchReply
    }

    package func sendLegacyLiveQuickSettings(
        connectionId id: String,
        keepId: UInt32?,
        sessionMode: String?,
        wire: StreamQuickSettingsWire
    ) async -> ScreenStateReply? {
        let sparseDelta = ScreenWriteDelta(keep: keepId, sessionMode: sessionMode, quickSettings: wire)
        return await restGateway.writeScreenDelta(for: id, delta: sparseDelta)
    }

    package func reconfigureMoonlight(
        hostId id: String,
        settings: StreamQuickSettings,
        path: StreamLiveReconfigurePath,
        onStateChanged: () -> Void,
        reconfigure: (String, StreamQuickSettings) async -> Bool
    ) async {
        guard path == .fastPath3Reconnect else { return }
        liveReconfigureState = .switching
        onStateChanged()
        let applied = await reconfigure(id, settings)
        liveReconfigureState = .idle
        if !applied {
            liveReconfigureHelperNote = "restart_required"
        }
        onStateChanged()
    }
}

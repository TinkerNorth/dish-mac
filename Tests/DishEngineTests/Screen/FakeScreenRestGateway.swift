// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
@testable import DishEngine

/// Zero-socket in-memory `ScreenRestGateway` double for `< 1 ms` Screen collaborator tests.
@MainActor
final class FakeScreenRestGateway: ScreenRestGateway {
    var protocol8Hosts: Set<String> = []
    var restTargets: [String: ScreenRestTarget] = [:]
    var screenStateReply: ScreenStateReply?
    var writeDeltaReply: ScreenStateReply?
    var closeAppReply: ScreenStateReply?
    var targetsReply: ScreenTargetsReply?
    var libraryResult: ScreenLibraryFetchResult?
    var artResult: AppArtFetchResult = .unavailable
    var overlayResult = true
    var sleepResult = true
    var createStreamReply: MultiStreamReply?
    var patchStreamReply: MultiStreamReply?
    var fetchStreamsReply: MultiStreamStreamsReply?
    var deleteStreamReply: MultiStreamReply?
    var displaysReply: MultiStreamDisplaysReply?
    var inputPolicyReply: MultiStreamReply?
    var panicMuteReply: MultiStreamReply?

    private(set) var writtenDeltas: [(String, ScreenWriteDelta)] = []
    private(set) var createdRequests: [(String, CreateStreamRequest)] = []
    private(set) var patchedRequests: [(String, UInt32, PatchStreamRequest)] = []
    private(set) var deletedStreams: [(String, UInt32, Bool)] = []
    private(set) var targetsFetches: [String] = []
    private(set) var overlayCalls: [(String, ScreenCastOverlayMode)] = []

    func screenRestTarget(for id: String) async -> ScreenRestTarget? {
        restTargets[id]
    }

    func speaksProtocol8(for id: String) -> Bool {
        protocol8Hosts.contains(id)
    }

    func fetchScreenState(for _: String) async -> ScreenStateReply? {
        screenStateReply
    }

    func writeScreenDelta(for id: String, delta: ScreenWriteDelta) async -> ScreenStateReply? {
        writtenDeltas.append((id, delta))
        return writeDeltaReply
    }

    func closeScreenApp(for _: String, appId _: String, force _: Bool) async -> ScreenStateReply? {
        closeAppReply
    }

    func fetchScreenTargets(for id: String) async -> ScreenTargetsReply? {
        targetsFetches.append(id)
        return targetsReply
    }

    func fetchScreenLibrary(for _: String, ifNoneMatch _: String?) async -> ScreenLibraryFetchResult? {
        libraryResult
    }

    func fetchScreenAppArt(
        for _: String,
        appId _: String,
        variant _: ScreenAppArtVariant,
        ifNoneMatch _: String?
    ) async -> AppArtFetchResult {
        artResult
    }

    func setScreenOverlay(for id: String, mode: ScreenCastOverlayMode) async -> Bool {
        overlayCalls.append((id, mode))
        return overlayResult
    }

    func sleepHost(for _: String) async -> Bool {
        sleepResult
    }

    func createScreenStream(for id: String, request: CreateStreamRequest) async -> MultiStreamReply? {
        createdRequests.append((id, request))
        return createStreamReply
    }

    func patchScreenStream(for id: String, streamId: UInt32, request: PatchStreamRequest) async -> MultiStreamReply? {
        patchedRequests.append((id, streamId, request))
        return patchStreamReply
    }

    func fetchScreenStreams(for _: String) async -> MultiStreamStreamsReply? {
        fetchStreamsReply
    }

    func deleteScreenStream(for id: String, streamId: UInt32, stopApp: Bool) async -> MultiStreamReply? {
        deletedStreams.append((id, streamId, stopApp))
        return deleteStreamReply
    }

    func fetchScreenDisplays(for _: String) async -> MultiStreamDisplaysReply? {
        displaysReply
    }

    func setStreamInputPolicy(for _: String, streamId _: UInt32, mode _: StreamInputControlMode) async -> MultiStreamReply? {
        inputPolicyReply
    }

    func setRosterPanicMute(for _: String, muted _: Bool) async -> MultiStreamReply? {
        panicMuteReply
    }
}

/// Zero-UserDefaults in-memory `ScreenGrantRepository` double for `< 1 ms` collaborator tests.
final class InMemoryScreenGrantRepository: ScreenGrantRepository {
    var grants: [String: RememberedScreenGrant] = [:]
    var pcOverrides: [String: StreamSettingsOverride] = [:]
    var appOverrides: [String: StreamSettingsOverride] = [:]
    var clipboardEnabled: Set<String> = []
    var swapCommandControlHosts: Set<String> = []

    func allScreenGrants() -> [String: RememberedScreenGrant] {
        grants
    }

    func markScreenRevoked(for id: String) {
        var grant = grants[id] ?? RememberedScreenGrant(granted: false)
        grant.granted = false
        grants[id] = grant
    }

    func rememberScreenApps(_ apps: [ScreenApp], for id: String) {
        var grant = grants[id] ?? RememberedScreenGrant(granted: true)
        grant.apps = apps
        grants[id] = grant
    }

    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        pcOverrides[connectionId] ?? StreamSettingsOverride()
    }

    func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String) {
        pcOverrides[connectionId] = override
    }

    func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride {
        appOverrides["\(connectionId):\(appId)"] ?? StreamSettingsOverride()
    }

    func clipboardSyncEnabled(for connectionId: String) -> Bool {
        clipboardEnabled.contains(connectionId)
    }

    func swapCommandControl(for connectionId: String) -> Bool {
        swapCommandControlHosts.contains(connectionId)
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Authenticated endpoint context for protocol-6/7/8 `/api/screen*` calls.
package struct ScreenRestTarget {
    package let connectionId: String
    package let ip: String
    package let httpPort: Int
    package let deviceId: String
    package let hmacProof: String
    package let pairingKeyData: Data
    package let connection: WifiConnection?

    package init(
        connectionId: String,
        ip: String,
        httpPort: Int,
        deviceId: String,
        hmacProof: String,
        pairingKeyData: Data,
        connection: WifiConnection? = nil
    ) {
        self.connectionId = connectionId
        self.ip = ip
        self.httpPort = httpPort
        self.deviceId = deviceId
        self.hmacProof = hmacProof
        self.pairingKeyData = pairingKeyData
        self.connection = connection
    }
}

/// Result of fetching `GET /api/screen/library` with optional ETag revalidation.
package typealias ScreenLibraryFetchResult = (response: ScreenLibraryResponse?, etag: String?, notModified: Bool)

/// Narrow protocol port isolating Screen control-plane collaborators from `WifiConnectionManager`
/// and `URLSession`, unlocking `< 1 ms` coordinator unit tests over `FakeScreenRestGateway`.
@MainActor
package protocol ScreenRestGateway: AnyObject {
    func screenRestTarget(for id: String) async -> ScreenRestTarget?
    func speaksProtocol8(for id: String) -> Bool
    func fetchScreenState(for id: String) async -> ScreenStateReply?
    func writeScreenDelta(for id: String, delta: ScreenWriteDelta) async -> ScreenStateReply?
    func closeScreenApp(for id: String, appId: String, force: Bool) async -> ScreenStateReply?
    func fetchScreenTargets(for id: String) async -> ScreenTargetsReply?
    func fetchScreenLibrary(for id: String, ifNoneMatch: String?) async -> ScreenLibraryFetchResult?
    func fetchScreenAppArt(
        for id: String,
        appId: String,
        variant: ScreenAppArtVariant,
        ifNoneMatch: String?
    ) async -> AppArtFetchResult
    func setScreenOverlay(for id: String, mode: ScreenCastOverlayMode) async -> Bool
    func sleepHost(for id: String) async -> Bool
    func createScreenStream(for id: String, request: CreateStreamRequest) async -> MultiStreamReply?
    func patchScreenStream(for id: String, streamId: UInt32, request: PatchStreamRequest) async -> MultiStreamReply?
    func fetchScreenStreams(for id: String) async -> MultiStreamStreamsReply?
    func deleteScreenStream(for id: String, streamId: UInt32, stopApp: Bool) async -> MultiStreamReply?
    func fetchScreenDisplays(for id: String) async -> MultiStreamDisplaysReply?
    func setStreamInputPolicy(for id: String, streamId: UInt32, mode: StreamInputControlMode) async -> MultiStreamReply?
    func setRosterPanicMute(for id: String, muted: Bool) async -> MultiStreamReply?
}

package extension ScreenRestGateway {
    func closeScreenApp(for id: String, appId: String) async -> ScreenStateReply? {
        await closeScreenApp(for: id, appId: appId, force: false)
    }

    func fetchScreenLibrary(for id: String) async -> ScreenLibraryFetchResult? {
        await fetchScreenLibrary(for: id, ifNoneMatch: nil)
    }

    func fetchScreenAppArt(for id: String, appId: String) async -> AppArtFetchResult {
        await fetchScreenAppArt(for: id, appId: appId, variant: .cover, ifNoneMatch: nil)
    }

    func deleteScreenStream(for id: String, streamId: UInt32) async -> MultiStreamReply? {
        await deleteScreenStream(for: id, streamId: streamId, stopApp: false)
    }
}

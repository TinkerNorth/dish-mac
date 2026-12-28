// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Authenticated Protocol 8 Multi-Stream REST wrappers on `WifiConnectionManager`.
extension WifiConnectionManager {

    func createScreenStream(for id: String, request: CreateStreamRequest) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.postScreenStream(
            ip: target.ip,
            port: target.httpPort,
            request: request,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func patchScreenStream(for id: String, streamId: UInt32, request: PatchStreamRequest) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.patchScreenStream(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            request: request,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func deleteScreenStream(for id: String, streamId: UInt32) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.deleteScreenStream(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func fetchScreenDisplays(for id: String) async -> MultiStreamDisplaysReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await http.getScreenDisplays(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    func setStreamInputPolicy(for id: String, streamId: UInt32, mode: StreamInputControlMode) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.postStreamInputPolicy(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            mode: mode,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func setRosterPanicMute(for id: String, muted: Bool) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.postRosterPanicMute(
            ip: target.ip,
            port: target.httpPort,
            muted: muted,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }
}

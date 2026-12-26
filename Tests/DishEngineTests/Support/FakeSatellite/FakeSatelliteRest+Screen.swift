// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

// MARK: - Protocol-6 screen, sound and apps routes on FakeSatellite

extension FakeSatelliteRest {

    func getScreen(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenGets += 1
            let body = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return FakeSatelliteHttp.json(200, raw: body)
        }
    }

    func postScreen(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenPosts.append(body)
            if let forced = state.forcedScreenPostError {
                return FakeSatelliteHttp.json(forced.status, ["error": forced.error])
            }
            state.screenEpoch &+= 1
            let response = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return FakeSatelliteHttp.json(200, raw: response)
        }
    }

    func deleteScreenApp(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        let appId = String(request.plainPath.dropFirst("/api/screen/apps/".count))
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            if appId == "desktop" {
                return FakeSatelliteHttp.json(400, ["error": "cannotCloseDesktop"])
            }
            if request.query["force"] == "true" {
                state.screenForceDeletes.append(appId)
            } else {
                state.screenDeletes.append(appId)
            }
            state.screenEpoch &+= 1
            let response = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return FakeSatelliteHttp.json(200, raw: response)
        }
    }

    func getScreenTargets(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenTargetsGets += 1
            let response = state.screenTargetsJSON ?? #"{"searching":false,"targets":[]}"#
            return FakeSatelliteHttp.json(200, raw: response)
        }
    }

    static func defaultScreenJSON(epoch: UInt32) -> String {
        """
        {"epoch":\(epoch),
         "apps":[
           {"id":"desktop","kind":"desktop","name":"Desktop","running":true},
           {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture","running":false}
         ],
         "app":null,
         "video":{"on":"none"},
         "audio":{"on":"none","route":"picture"},
         "ended":null}
        """
    }
}

extension FakeSatellite {

    var allowScreen: Bool {
        get { store.with { $0.allowScreen } }
        set {
            store.with {
                if $0.allowScreen != newValue {
                    $0.allowScreen = newValue
                    if $0.lastScreenRequested {
                        $0.epoch &+= 1
                    }
                }
            }
        }
    }

    var screenDenyReason: String {
        get { store.with { $0.screenDenyReason } }
        set { store.with { $0.screenDenyReason = newValue } }
    }

    var screenEpoch: UInt32 {
        get { store.with { $0.screenEpoch } }
        set { store.with { $0.screenEpoch = newValue } }
    }

    var screenStateJSON: String? {
        get { store.with { $0.screenStateJSON } }
        set { store.with { $0.screenStateJSON = newValue } }
    }

    var screenTargetsJSON: String? {
        get { store.with { $0.screenTargetsJSON } }
        set { store.with { $0.screenTargetsJSON = newValue } }
    }

    var forcedScreenPostError: (status: Int, error: String)? {
        get { store.with { $0.forcedScreenPostError } }
        set { store.with { $0.forcedScreenPostError = newValue } }
    }

    var screenPosts: [[String: Any]] {
        store.with { $0.screenPosts }
    }

    var screenDeletes: [String] {
        store.with { $0.screenDeletes }
    }

    var screenForceDeletes: [String] {
        store.with { $0.screenForceDeletes }
    }

    var screenGets: Int {
        store.with { $0.screenGets }
    }

    var screenTargetsGets: Int {
        store.with { $0.screenTargetsGets }
    }

    @discardableResult
    func injectScreenState(epoch: UInt32) -> Bool {
        store.with { $0.screenEpoch = epoch }
        return udp.sendToActive(opcode: FakeSatelliteOpcode.screenState, payload: FakeSatelliteCrypto.be32(epoch))
    }
}

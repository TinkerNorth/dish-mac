// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

// MARK: - Protocol-6/8 screen, sound, multi-stream, and apps routes on FakeSatellite

extension FakeSatelliteRest {

    func getScreen(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        return store.with { state in
            if let forced = state.forcedScreenGetError {
                return FakeSatelliteHttp.json(forced.status, ["error": forced.error, "code": forced.code])
            }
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

    func getScreenStreams(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenStreamsGets += 1
            let response = state.screenStreamsJSON ?? #"{"streams":[],"sessions":[],"panicMutedGuests":false}"#
            return FakeSatelliteHttp.json(200, raw: response)
        }
    }

    func postScreenStreams(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenStreamPosts.append(body)
            if let forced = state.forcedScreenStreamPostError {
                return FakeSatelliteHttp.json(forced.status, raw: forced.bodyJSON)
            }
            state.screenEpoch &+= 1
            let raw = state.screenStreamCreateJSON ?? Self.defaultCreateStreamJSON(port: udp.port)
            return FakeSatelliteHttp.json(201, raw: raw)
        }
    }

    func getScreenDisplays(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        if case let .unauthorized(code) = authenticate(request, body: [:]) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenDisplaysGets += 1
            let response = state.screenDisplaysJSON ?? Self.defaultDisplaysJSON()
            return FakeSatelliteHttp.json(200, raw: response)
        }
    }

    func postScreenPanicMute(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenPanicMutePosts.append(body)
            return FakeSatelliteHttp.json(200, ["ok": true])
        }
    }

    func postScreenOverlay(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenOverlayPosts.append(body)
            return FakeSatelliteHttp.json(200, ["ok": true])
        }
    }

    func screenStreamSubroute(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let tail = request.plainPath.dropFirst("/api/screen/streams/".count)
        let parts = tail.split(separator: "/").map(String.init)
        guard let sid = parts.first.flatMap(UInt32.init) else {
            return FakeSatelliteHttp.json(400, ["error": "bad streamId"])
        }
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state in
            guard state.activeToken != nil, state.lastScreenRequested, state.allowScreen else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            switch (request.method, parts.count) {
            case ("PATCH", 1):
                state.screenStreamPatches.append((streamId: sid, body: body))
                let raw = state.screenStreamPatchJSON ?? #"{"ok":true,"fastPath":2}"#
                return FakeSatelliteHttp.json(200, raw: raw)
            case ("DELETE", 1):
                state.screenStreamDeletes.append((streamId: sid, stopApp: request.query["stopApp"]))
                return FakeSatelliteHttp.json(200, ["ok": true])
            case ("POST", 2) where parts[1] == "input-policy":
                state.screenInputPolicyPosts.append((streamId: sid, body: body))
                return FakeSatelliteHttp.json(200, ["ok": true])
            default:
                return FakeSatelliteHttp.json(404, ["error": "unknown route"])
            }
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

    static func defaultCreateStreamJSON(port: UInt16) -> String {
        """
        {"ok":true,
         "streamId":801,
         "port":\(port),
         "salt":"00112233445566778899aabbccddeeff",
         "viewerTag":"1e79070dc43a730d",
         "aead":"aes256gcm",
         "fastPath":1,
         "stream":{
           "streamId":801,
           "displaySourceId":"primary",
           "displayKind":"physical",
           "inputPolicy":"interactive",
           "video":{"codec":"hevc","width":1920,"height":1080,"fps":60},
           "audio":{"codec":"opus","channels":2,"sampleRate":48000,"frameUs":5000}
         }}
        """
    }

    static func defaultDisplaysJSON() -> String {
        """
        {"displays":[
           {"id":"disp-1","label":"Display 1","kind":"physical","primary":true,"width":2560,"height":1440,"refreshHz":120,"attachCount":1}
         ],
         "virtualDisplayDriver":{"id":"vdd","installed":true,"versionState":"current","maxDisplays":4},
         "maxVirtualDisplays":4,
         "activeVirtualDisplays":0}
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

    var screenStreamsJSON: String? {
        get { store.with { $0.screenStreamsJSON } }
        set { store.with { $0.screenStreamsJSON = newValue } }
    }

    var screenDisplaysJSON: String? {
        get { store.with { $0.screenDisplaysJSON } }
        set { store.with { $0.screenDisplaysJSON = newValue } }
    }

    var screenStreamCreateJSON: String? {
        get { store.with { $0.screenStreamCreateJSON } }
        set { store.with { $0.screenStreamCreateJSON = newValue } }
    }

    var screenStreamPatchJSON: String? {
        get { store.with { $0.screenStreamPatchJSON } }
        set { store.with { $0.screenStreamPatchJSON = newValue } }
    }

    var forcedScreenGetError: (status: Int, code: String, error: String)? {
        get { store.with { $0.forcedScreenGetError } }
        set { store.with { $0.forcedScreenGetError = newValue } }
    }

    var forcedScreenPostError: (status: Int, error: String)? {
        get { store.with { $0.forcedScreenPostError } }
        set { store.with { $0.forcedScreenPostError = newValue } }
    }

    var forcedScreenStreamPostError: (status: Int, bodyJSON: String)? {
        get { store.with { $0.forcedScreenStreamPostError } }
        set { store.with { $0.forcedScreenStreamPostError = newValue } }
    }

    var screenPosts: [[String: Any]] {
        store.with { $0.screenPosts }
    }

    var screenStreamPosts: [[String: Any]] {
        store.with { $0.screenStreamPosts }
    }

    var screenStreamPatches: [(streamId: UInt32, body: [String: Any])] {
        store.with { $0.screenStreamPatches }
    }

    var screenStreamDeletes: [(streamId: UInt32, stopApp: String?)] {
        store.with { $0.screenStreamDeletes }
    }

    var screenInputPolicyPosts: [(streamId: UInt32, body: [String: Any])] {
        store.with { $0.screenInputPolicyPosts }
    }

    var screenPanicMutePosts: [[String: Any]] {
        store.with { $0.screenPanicMutePosts }
    }

    var screenOverlayPosts: [[String: Any]] {
        store.with { $0.screenOverlayPosts }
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

    var screenDisplaysGets: Int {
        store.with { $0.screenDisplaysGets }
    }

    var screenStreamsGets: Int {
        store.with { $0.screenStreamsGets }
    }

    @discardableResult
    func injectScreenState(epoch: UInt32) -> Bool {
        store.with { $0.screenEpoch = epoch }
        return udp.sendToActive(opcode: FakeSatelliteOpcode.screenState, payload: FakeSatelliteCrypto.be32(epoch))
    }
}

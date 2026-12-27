// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The HTTP requests a Moonlight host answers (Wolf rest/servers.cpp routes),
// as path and query only: the engine's own HTTP/1.1 client opens the socket,
// plain on the HTTP port or mutual TLS on the HTTPS port. Ports are never
// assumed here; the caller passes what /serverinfo said. Every request
// carries the client's `uniqueid` and, as real clients do, a `uuid` nonce
// so no cache in between answers twice.

import Foundation

/// One request: where, how, and what.
public struct MoonlightHttpRequest: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    public var tls: Bool
    public var pathAndQuery: String

    public init(host: String, port: UInt16, tls: Bool, pathAndQuery: String) {
        self.host = host
        self.port = port
        self.tls = tls
        self.pathAndQuery = pathAndQuery
    }
}

/// A host as the requests need it.
public struct MoonlightEndpoint: Equatable, Sendable {
    public var address: String
    public var httpPort: UInt16
    public var httpsPort: UInt16

    public init(address: String, httpPort: UInt16 = MoonlightProtocol.httpPort, httpsPort: UInt16 = MoonlightProtocol.httpsPort) {
        self.address = address
        self.httpPort = httpPort
        self.httpsPort = httpsPort
    }
}

/// What a /launch asks for: the lowest stream the protocol expresses, since
/// the dish negotiates the streams and then discards them.
public struct MoonlightLaunchRequest: Equatable, Sendable {
    public static let mode = "1280x720x30"
    /// Stereo: channel mask 0x3 in the high half, two channels in the low.
    public static let surroundAudioInfo = "196610"

    public var appId: String
    /// The 16-byte key the control & audio streams are sealed with, minted per launch.
    public var rikey: Data
    /// Four random bytes read little-endian as a signed 32-bit number and
    /// sent in decimal, as real clients do; a host keys nothing on its sign.
    public var rikeyId: Int32
    public var mode: String
    public var surroundAudioInfo: String
    public var localAudioPlayMode: Bool
    public var virtualDisplay: Bool
    public var scaleFactor: Int?
    public var clientName: String?
    /// Optional explicit HDR10 flag (`hdrMode=1|0`) sent on `/launch` and `/resume` (D-103).
    public var hdrMode: Bool?
    /// Optional explicit mode (`WxHxFPS`) sent on `/resume` for live mid-stream renegotiation (D-103).
    public var resumeMode: String?

    public init(
        appId: String,
        rikey: Data,
        rikeyId: Int32,
        mode: String = MoonlightLaunchRequest.mode,
        surroundAudioInfo: String = MoonlightLaunchRequest.surroundAudioInfo,
        localAudioPlayMode: Bool = true,
        virtualDisplay: Bool = false,
        scaleFactor: Int? = nil,
        clientName: String? = nil,
        hdrMode: Bool? = nil,
        resumeMode: String? = nil
    ) {
        self.appId = appId
        self.rikey = rikey
        self.rikeyId = rikeyId
        self.mode = mode
        self.surroundAudioInfo = surroundAudioInfo
        self.localAudioPlayMode = localAudioPlayMode
        self.virtualDisplay = virtualDisplay
        self.scaleFactor = scaleFactor
        self.clientName = clientName
        self.hdrMode = hdrMode
        self.resumeMode = resumeMode
    }
}

public enum MoonlightUrls {
    public static func serverInfo(_ endpoint: MoonlightEndpoint, tls: Bool, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: tls, path: "/serverinfo", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    public static func pair(_ endpoint: MoonlightEndpoint, tls: Bool, params: [(String, String)], nonce: String) -> MoonlightHttpRequest {
        MoonlightHttpRequest(
            host: endpoint.address,
            port: tls ? endpoint.httpsPort : endpoint.httpPort,
            tls: tls,
            pathAndQuery: "/pair?" + query(params + [("uuid", nonce)])
        )
    }

    public static func appList(_ endpoint: MoonlightEndpoint, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: true, path: "/applist", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    public static func appAsset(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        appId: String,
        nonce: String
    ) -> MoonlightHttpRequest {
        request(
            endpoint,
            tls: true,
            path: "/appasset",
            params: [("appid", appId), ("AssetType", "2"), ("AssetIdx", "0")],
            uniqueId: uniqueId,
            nonce: nonce
        )
    }

    /// Apollo / Vibepollo one-time-passphrase pairing request (`/pair?phrase=otppair...`).
    public static func apolloOtpPair(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        pin: String,
        passphrase: String,
        clientName: String,
        nonce: String
    ) -> MoonlightHttpRequest {
        request(
            endpoint,
            tls: false,
            path: "/pair",
            params: [
                ("devicename", clientName),
                ("updateState", "1"),
                ("phrase", "otppair"),
                ("pin", pin),
                ("passphrase", passphrase)
            ],
            uniqueId: uniqueId,
            nonce: nonce
        )
    }

    public static func launch(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        launch: MoonlightLaunchRequest,
        nonce: String
    ) -> MoonlightHttpRequest {
        var params = [
            ("appid", launch.appId),
            ("mode", launch.mode),
            ("additionalStates", "1"),
            ("sops", "0"),
            ("rikey", hexEncodeLower(launch.rikey)),
            ("rikeyid", String(launch.rikeyId)),
            ("localAudioPlayMode", launch.localAudioPlayMode ? "1" : "0"),
            ("surroundAudioInfo", launch.surroundAudioInfo)
        ]
        if launch.virtualDisplay {
            params.append(("virtualDisplay", "1"))
        }
        if let hdrMode = launch.hdrMode {
            params.append(("hdrMode", hdrMode ? "1" : "0"))
        }
        if let scale = launch.scaleFactor {
            params.append(("scaleFactor", String(scale)))
        }
        if let name = launch.clientName, !name.isEmpty {
            params.append(("clientName", name))
        }
        return request(endpoint, tls: true, path: "/launch", params: params, uniqueId: uniqueId, nonce: nonce)
    }

    /// Joining the session the host already runs for this client (or live mode/HDR renegotiation).
    public static func resume(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        launch: MoonlightLaunchRequest,
        nonce: String
    ) -> MoonlightHttpRequest {
        var params = [
            ("rikey", hexEncodeLower(launch.rikey)),
            ("rikeyid", String(launch.rikeyId)),
            ("surroundAudioInfo", launch.surroundAudioInfo)
        ]
        if let resumeMode = launch.resumeMode, !resumeMode.isEmpty {
            params.append(("mode", resumeMode))
        }
        if let hdrMode = launch.hdrMode {
            params.append(("hdrMode", hdrMode ? "1" : "0"))
        }
        if launch.virtualDisplay {
            params.append(("virtualDisplay", "1"))
        }
        return request(endpoint, tls: true, path: "/resume", params: params, uniqueId: uniqueId, nonce: nonce)
    }

    public static func cancel(_ endpoint: MoonlightEndpoint, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: true, path: "/cancel", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    /// `application/x-www-form-urlencoded`: letters, digits and `.-*_` as
    /// they are, a space as `+`, everything else as percent-encoded UTF-8.
    public static func formEncode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            switch byte {
            case 0x30 ... 0x39, 0x41 ... 0x5A, 0x61 ... 0x7A, 0x2E, 0x2D, 0x2A, 0x5F:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", locale: Locale(identifier: "en_US_POSIX"), byte))
            }
        }
        return out
    }

    static func query(_ params: [(String, String)]) -> String {
        params.map { "\($0.0)=\(formEncode($0.1))" }.joined(separator: "&")
    }

    private static func request(
        _ endpoint: MoonlightEndpoint, tls: Bool, path: String, params: [(String, String)], uniqueId: String, nonce: String
    ) -> MoonlightHttpRequest {
        let all = [("uniqueid", uniqueId)] + params + [("uuid", nonce)]
        return MoonlightHttpRequest(
            host: endpoint.address,
            port: tls ? endpoint.httpsPort : endpoint.httpPort,
            tls: tls,
            pathAndQuery: path + "?" + query(all)
        )
    }
}

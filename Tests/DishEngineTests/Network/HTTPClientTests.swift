// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Sub-5 ms direct unit tests covering `SatelliteControlHTTPClient`, `SatelliteScreenHTTPClient`,
/// and `SatelliteMultiStreamHTTPClient` over `StubHTTPTransport` (zero sockets, zero TLS).
final class HTTPClientTests: XCTestCase {

    func testControlSessionAndControllerSlotRoutes() async {
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("PUT", "/api/connections"):
                let body = """
                {"connectionId":"c1","token":"aa","sessionSalt":"0011223344556677",
                 "protocolVersion":8,"maxControllers":16,"controllers":[]}
                """
                return StubHTTPTransport.json(200, body, for: request)
            case ("GET", "/api/connections/c1"):
                return StubHTTPTransport.json(200, #"{"connectionId":"c1","epoch":7,"controllers":[]}"#, for: request)
            case ("DELETE", "/api/connections/c1"):
                return StubHTTPTransport.json(200, #"{}"#, for: request)
            case ("PUT", "/api/connections/c1/controllers/0"):
                return StubHTTPTransport.json(200, #"{"epoch":8}"#, for: request)
            case ("DELETE", "/api/connections/c1/controllers/0"):
                return StubHTTPTransport.json(200, #"{"epoch":9}"#, for: request)
            default:
                return StubHTTPTransport.json(200, #"{}"#, for: request)
            }
        }
        let client = HTTPClient(transport: transport)

        let put = await client.control.putSession(
            ip: "10.0.0.2", port: 9443, deviceId: "dev-1", deviceName: "Mac", hmacProof: "proof-1", controllers: []
        )
        XCTAssertEqual(put.httpStatus, 200)
        XCTAssertEqual(put.connectionId, "c1")
        XCTAssertEqual(transport.recorded.first?.value(forHTTPHeaderField: "X-Device-Id"), "dev-1")
        XCTAssertEqual(transport.recorded.first?.value(forHTTPHeaderField: "X-Hmac-Proof"), "proof-1")

        let view = await client.control.getSession(
            ip: "10.0.0.2", port: 9443, connectionId: "c1", deviceId: "dev-1", hmacProof: "proof-1"
        )
        XCTAssertEqual(view.epoch, 7)

        let del = await client.control.deleteSession(
            ip: "10.0.0.2", port: 9443, connectionId: "c1", deviceId: "dev-1", hmacProof: "proof-1"
        )
        XCTAssertEqual(del.status, 200)

        let putCtrl = await client.control.putController(
            ip: "10.0.0.2", port: 9443, connectionId: "c1", deviceId: "dev-1", hmacProof: "proof-1", descriptor: ControllerDescriptor()
        )
        XCTAssertEqual(putCtrl.epoch, 8)

        let delCtrl = await client.control.deleteController(
            ip: "10.0.0.2", port: 9443, connectionId: "c1", ctrlIdx: 0, deviceId: "dev-1", hmacProof: "proof-1"
        )
        XCTAssertEqual(delCtrl.epoch, 9)
    }

    func testControlUnpairCatalogCapabilitiesSleepAndProbeRoutes() async {
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("DELETE", "/api/pair"):
                return StubHTTPTransport.json(401, #"{"code":"NOT_PAIRED"}"#, for: request)
            case ("GET", "/api/catalog"):
                return StubHTTPTransport.json(200, #"{"locale":"en","serverVersion":"2.6.0","controllerTypes":[]}"#, for: request)
            case ("GET", "/api/server/capabilities"):
                return StubHTTPTransport.json(200, #"{"serverVersion":"2.6.0"}"#, for: request)
            case ("POST", "/api/host/sleep"):
                return StubHTTPTransport.json(204, "", for: request)
            case ("GET", "/api/host"):
                return StubHTTPTransport.json(404, "", for: request)
            default:
                return StubHTTPTransport.json(200, #"{}"#, for: request)
            }
        }
        let client = HTTPClient(transport: transport)

        let unpair = await client.control.unpair(ip: "10.0.0.2", port: 9443, deviceId: "dev-1", hmacProof: "proof-1")
        XCTAssertEqual(unpair.status, 401)
        XCTAssertEqual(unpair.code, "NOT_PAIRED")

        let catalog = await client.control.getCatalog(ip: "10.0.0.2", port: 9443)
        XCTAssertEqual(catalog.serverVersion, "2.6.0")

        let caps = await client.control.getCapabilities(ip: "10.0.0.2", port: 9443)
        XCTAssertTrue(caps.reachable)

        let slept = await client.control.postHostSleep(ip: "10.0.0.2", port: 9443, deviceId: "dev-1", hmacProof: "proof-1")
        XCTAssertTrue(slept)

        let probed = await client.control.probeHostReachable(ip: "10.0.0.2", port: 9443)
        XCTAssertTrue(probed, "404 on /api/host falls back to /api/server/capabilities")
    }

    func testScreenRoutesHandleForbiddenLibraryEtagAndOverlay() async {
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("GET", "/api/screen"):
                return StubHTTPTransport.json(403, #"{"error":"Denied","code":"SCREEN_NOT_GRANTED"}"#, for: request)
            case ("GET", "/api/screen/library"):
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"v2\"" {
                    return StubHTTPTransport.raw(304, Data(), headers: ["ETag": "\"v2\""], for: request)
                }
                return StubHTTPTransport.raw(200, Data(#"{"apps":[]}"#.utf8), headers: ["ETag": "\"v2\""], for: request)
            case ("POST", "/api/screen/overlay"):
                return StubHTTPTransport.json(200, #"{}"#, for: request)
            default:
                return StubHTTPTransport.json(200, #"{"epoch":1}"#, for: request)
            }
        }
        let client = HTTPClient(transport: transport)

        let denied = await client.screen.getScreen(
            ip: "10.0.0.2", port: 9443, deviceId: "d", hmacProof: "p", acceptLanguage: "de"
        )
        XCTAssertEqual(denied.httpStatus, 403)
        XCTAssertEqual(denied.code, ProtocolConstants.screenNotGrantedCode)
        XCTAssertEqual(transport.recorded.first?.value(forHTTPHeaderField: "Accept-Language"), "de")

        let libFresh = await client.screen.getScreenLibrary(ip: "10.0.0.2", port: 9443, deviceId: "d", hmacProof: "p")
        XCTAssertFalse(libFresh.notModified)
        XCTAssertEqual(libFresh.etag, "\"v2\"")

        let lib304 = await client.screen.getScreenLibrary(
            ip: "10.0.0.2", port: 9443, deviceId: "d", hmacProof: "p", ifNoneMatch: "\"v2\""
        )
        XCTAssertTrue(lib304.notModified)
        XCTAssertEqual(lib304.etag, "\"v2\"")

        let overlayOk = await client.screen.postScreenOverlay(
            ip: "10.0.0.2", port: 9443, mode: .pinned, deviceId: "d", hmacProof: "p"
        )
        XCTAssertTrue(overlayOk)
    }

    func testScreenAppArtValidatesMagicBytesAnd304() async {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            if path == "/api/screen/apps/hades/art" {
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"art1\"" {
                    return StubHTTPTransport.raw(304, Data(), for: request)
                }
                return StubHTTPTransport.raw(200, pngBytes, headers: ["ETag": "\"art1\""], for: request)
            }
            return StubHTTPTransport.raw(200, Data("not-an-image".utf8), for: request)
        }
        let client = HTTPClient(transport: transport)

        let artOk = await client.screen.getScreenAppArt(ip: "10.0.0.2", port: 9443, appId: "hades", deviceId: "d", hmacProof: "p")
        XCTAssertEqual(artOk, .image(pngBytes, etag: "\"art1\""))

        let art304 = await client.screen.getScreenAppArt(
            ip: "10.0.0.2", port: 9443, appId: "hades", ifNoneMatch: "\"art1\"", deviceId: "d", hmacProof: "p"
        )
        XCTAssertEqual(art304, .notModified)

        let artBad = await client.screen.getScreenAppArt(ip: "10.0.0.2", port: 9443, appId: "bad", deviceId: "d", hmacProof: "p")
        XCTAssertEqual(artBad, .unavailable)
    }

    func testMultiStreamCreateAndMalformedPatch() async {
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/screen/streams" {
                let body = """
                {"ok":true,"streamId":42,"port":9880,"salt":"00112233445566778899aabbccddeeff",
                 "viewerTag":"abcd","aead":"aes256gcm","fastPath":1,"audioChannels":6}
                """
                return StubHTTPTransport.json(201, body, for: request)
            }
            return StubHTTPTransport.raw(200, Data("{broken".utf8), for: request)
        }
        let client = HTTPClient(transport: transport)

        let created = await client.multiStream.postScreenStream(
            ip: "10.0.0.2", port: 9443, request: CreateStreamRequest(), deviceId: "d", hmacProof: "p"
        )
        XCTAssertTrue(created.ok)
        XCTAssertEqual(created.streamId, 42)
        XCTAssertEqual(created.audioChannels, 6)
        XCTAssertNotNil(created.makeStreamOffer())

        let malformed = await client.multiStream.patchScreenStream(
            ip: "10.0.0.2", port: 9443, streamId: 42, request: PatchStreamRequest(), deviceId: "d", hmacProof: "p"
        )
        XCTAssertFalse(malformed.ok)
        XCTAssertEqual(malformed.code, "DECODE_ERROR")
    }

    func testMultiStreamConflictTimeoutAndPanicMute() async {
        let transport = StubHTTPTransport { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("DELETE", "/api/screen/streams/42"):
                let body = """
                {"ok":false,"error":"Limit reached","code":"VIRTUAL_DISPLAY_LIMIT_REACHED",
                 "fallbackAttachDisplayId":"disp-1"}
                """
                return StubHTTPTransport.json(409, body, for: request)
            case ("GET", "/api/screen/displays"):
                throw URLError(.timedOut)
            default:
                return StubHTTPTransport.json(200, #"{"ok":true,"panicMutedGuests":true}"#, for: request)
            }
        }
        let client = HTTPClient(transport: transport)

        let conflict = await client.multiStream.deleteScreenStream(
            ip: "10.0.0.2", port: 9443, streamId: 42, stopApp: false, deviceId: "d", hmacProof: "p"
        )
        XCTAssertEqual(conflict.httpStatus, 409)
        XCTAssertEqual(conflict.errorEnvelope?.fallbackAttachDisplayId, "disp-1")

        let timedOut = await client.multiStream.getScreenDisplays(
            ip: "10.0.0.2", port: 9443, deviceId: "d", hmacProof: "p"
        )
        XCTAssertFalse(timedOut.reachable)

        let muted = await client.multiStream.postRosterPanicMute(
            ip: "10.0.0.2", port: 9443, muted: true, deviceId: "d", hmacProof: "p"
        )
        XCTAssertTrue(muted.ok)
        XCTAssertEqual(muted.panicMutedGuests, true)
    }
}

private final class StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)
    private var requests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    var recorded: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        requests.append(request)
        lock.unlock()
        return try handler(request)
    }

    static func json(_ status: Int, _ body: String, for request: URLRequest) -> (Data, URLResponse) {
        raw(status, Data(body.utf8), headers: ["Content-Type": "application/json"], for: request)
    }

    static func raw(
        _ status: Int,
        _ body: Data,
        headers: [String: String] = [:],
        for request: URLRequest
    ) -> (Data, URLResponse) {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: nil, expectedContentLength: body.count, textEncodingName: nil)
        return (body, response)
    }
}

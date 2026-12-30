// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishEngine

/// A Satellite's HTTPS answers without a socket: the test's own words for each request, and the
/// requests as they came.
final class StubHTTPTransport: HTTPTransport, Sendable {
    private let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)
    private let requests = TestLockedBox<[URLRequest]>([], name: "test.http.requests")

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    /// A PC that is not there.
    static var nobody: StubHTTPTransport {
        StubHTTPTransport { _ in throw URLError(.cannotConnectToHost) }
    }

    var recorded: [URLRequest] {
        requests.get()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.mutate { $0.append(request) }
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

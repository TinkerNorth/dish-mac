// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The text of one HTTP/1.1 exchange with a Moonlight host, pure so it is
// tested without a socket: the request head the transport writes, and the
// reply's head and body framing, in the precedence RFC 9112 gives it:
// chunked wins over Content-Length, and with neither the body runs to the
// close the request asked for.

import DishCore
import Foundation

enum MoonlightHttpFraming {
    static let userAgent = "Dish/1.0"
    static let maxHeadBytes = 16 * 1024
    static let maxBodyBytes = 4 * 1024 * 1024
    static let maxTotalBufferBytes = maxHeadBytes + maxBodyBytes
    static let maxChunkLineBytes = 4 * 1024

    enum FramingError: Equatable, Sendable {
        case payloadTooLarge
        case malformed
    }

    struct Head: Equatable, Sendable {
        var status: Int
        var headers: [String: String]
        /// Where the body starts in the buffer the head was parsed from.
        var bodyStart: Int
    }

    enum Framing: Equatable {
        case chunked
        case contentLength(Int)
        case untilClose
        case invalid(FramingError)
    }

    enum BodyDecodeResult: Equatable {
        case incomplete
        case complete(Data)
        case failed(FramingError)
    }

    /// `GET`, the host with its port when it is not the scheme default, and
    /// `Connection: close` so the host drops its half once it has answered.
    static func requestHead(_ request: MoonlightHttpRequest) -> Data {
        let host = CustomConnectionAddressParser.uriHost(request.host)
        let defaultPort: UInt16 = request.tls ? 443 : 80
        let authority = request.port == defaultPort ? host : "\(host):\(request.port)"
        let lines = [
            "GET \(request.pathAndQuery) HTTP/1.1",
            "Host: \(authority)",
            "User-Agent: \(userAgent)",
            "Accept: */*",
            "Connection: close"
        ]
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// The reply's head once the blank line has arrived; nil while it has
    /// not. CRLF or bare LF both end a line; header names read lowercase.
    static func parseHead(_ buffer: Data) -> Head? {
        guard let end = headEnd(buffer), let text = String(bytes: buffer.prefix(end.headLength), encoding: .utf8) else { return nil }
        var lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        guard !lines.isEmpty, let status = parseStatus(lines.removeFirst()) else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        return Head(status: status, headers: headers, bodyStart: end.bodyStart)
    }

    /// Whether the head has ended within the size a host is allowed.
    static func headOverflowed(_ buffer: Data) -> Bool {
        headEnd(buffer) == nil && buffer.count >= maxHeadBytes
    }

    /// The reply once the head is in and the body is framed complete.
    static func reading(_ received: Data, closed: Bool) -> HostExchange<MoonlightHttpReply>.Reading {
        guard let head = parseHead(received) else {
            return headOverflowed(received) ? .done(.payloadTooLarge) : .incomplete
        }
        switch bodyResult(framing(head), from: received.dropFirst(head.bodyStart), closed: closed) {
        case .incomplete:
            return .incomplete
        case let .complete(body):
            return .done(MoonlightHttpReply(status: head.status, rawBody: body, headers: head.headers))
        case .failed(.payloadTooLarge):
            return .done(.payloadTooLarge)
        case .failed(.malformed):
            return .done(.malformed)
        }
    }

    static func framing(_ head: Head) -> Framing {
        if head.headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return .chunked
        }
        if let rawLength = head.headers["content-length"] {
            let trimmed = rawLength.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return .invalid(.malformed) }
            if let length = Int(trimmed) {
                guard length >= 0 else { return .invalid(.malformed) }
                return length > maxBodyBytes ? .invalid(.payloadTooLarge) : .contentLength(length)
            }
            let isUnsignedIntegerOverflow = trimmed.allSatisfy { $0.isASCII && $0.isNumber }
            return .invalid(isUnsignedIntegerOverflow ? .payloadTooLarge : .malformed)
        }
        return .untilClose
    }

    /// Decodes body bytes with strict size bounds, rejecting oversized or malformed framing.
    static func bodyResult(_ framing: Framing, from bytes: Data, closed: Bool) -> BodyDecodeResult {
        switch framing {
        case let .invalid(error):
            return .failed(error)
        case let .contentLength(length):
            guard length >= 0, length <= maxBodyBytes else { return .failed(.payloadTooLarge) }
            if bytes.count >= length {
                return .complete(Data(bytes.prefix(length)))
            }
            return closed ? .complete(Data(bytes)) : .incomplete
        case .untilClose:
            guard bytes.count <= maxBodyBytes else { return .failed(.payloadTooLarge) }
            return closed ? .complete(Data(bytes)) : .incomplete
        case .chunked:
            return decodeChunkedResult(bytes, closed: closed)
        }
    }

    /// Chunk size lines in hex (an extension after `;` ignored), a chunk,
    /// its CRLF, down to the zero chunk; oversized chunks or bodies fail immediately.
    static func decodeChunkedResult(_ bytes: Data, closed: Bool) -> BodyDecodeResult {
        guard bytes.count <= maxTotalBufferBytes else { return .failed(.payloadTooLarge) }
        var out = Data()
        var cursor = bytes.startIndex
        while true {
            guard let lineEnd = bytes[cursor...].firstIndex(of: 0x0A) else {
                if bytes.distance(from: cursor, to: bytes.endIndex) > maxChunkLineBytes {
                    return .failed(.malformed)
                }
                return closed ? .complete(out) : .incomplete
            }
            let line = String(bytes: bytes[cursor ..< lineEnd], encoding: .utf8) ?? ""
            let sizeText = line.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            guard !sizeText.isEmpty, sizeText.allSatisfy(\.isHexDigit) else {
                return .failed(.malformed)
            }
            guard let parsedSize = UInt64(sizeText, radix: 16),
                  parsedSize <= UInt64(maxBodyBytes - out.count) else
            {
                return .failed(.payloadTooLarge)
            }
            let size = Int(parsedSize)
            if size == 0 {
                return .complete(out)
            }
            let chunkStart = bytes.index(after: lineEnd)
            let available = bytes.distance(from: chunkStart, to: bytes.endIndex)
            guard available >= size + 2 else {
                if closed {
                    let take = min(available, size)
                    out.append(bytes[chunkStart ..< bytes.index(chunkStart, offsetBy: take)])
                    return .complete(out)
                }
                return .incomplete
            }
            let chunkEnd = bytes.index(chunkStart, offsetBy: size)
            out.append(bytes[chunkStart ..< chunkEnd])
            cursor = bytes.index(chunkEnd, offsetBy: 2)
        }
    }

    private static func headEnd(_ buffer: Data) -> (headLength: Int, bodyStart: Int)? {
        if let range = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
            return (range.lowerBound, range.upperBound)
        }
        if let range = buffer.range(of: Data([0x0A, 0x0A])) {
            return (range.lowerBound, range.upperBound)
        }
        return nil
    }

    /// `HTTP/1.1 200 OK` → 200; anything that is not a status line → nil.
    private static func parseStatus(_ line: String) -> Int? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]), (100 ... 599).contains(status) else { return nil }
        return status
    }
}

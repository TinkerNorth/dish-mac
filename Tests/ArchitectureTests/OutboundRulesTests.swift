// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every request leaves by a door of `Outbound`, where the proxy, the budget and the cookies are
/// settled once. A connection made anywhere else would settle them again, or forget to.
final class OutboundRulesTests: XCTestCase {

    private static let owner = "Sources/DishEngine/Network/Outbound.swift"
    /// A connection or a session of one's own, what runs on the shared session without saying so, and the
    /// idle timer that reads like a deadline.
    private static let ownDoor = [
        #"\b(?:NWConnection|URLSession)(?:\.init)?\("#,
        #"\b(?:NWConnection|URLSession)\??\s*=\s*\.init\("#,
        #"\.init\(\s*to:[^)]*using:"#,
        #"\bNWConnectionGroup\b|\bnw_connection_create|\bCFStreamCreatePair|\bgetStreamsToHost\b|\bNSURLConnection\b|\bWKWebView\b"#,
        #"URLSessionConfiguration|\bURLSession(?:\s*=)?\s*\.shared|\btimeoutInterval\b"#,
        #"\bAsyncImage\b|\bcontentsOf:\s*(?:URL\(\s*string:|[^)]*https?:)"#
    ].joined(separator: "|")
    /// Files permitted to call `Data(contentsOf:)` / `String(contentsOf:)` for local disk reads only.
    private static let localContentsOfReaders: Set = [
        "Sources/Dish/Services/AppArtworkCache.swift",
        "Sources/Dish/Services/DiagnosticsMailer.swift",
        "Sources/Dish/Services/ThirdPartyNotice.swift",
        "Sources/DishBench/ReportRun.swift",
        "Sources/DishCore/ControllerDb/BundledControllerDb.swift",
        "Sources/DishEngine/ControllerDb/ControllerDbCache.swift",
        "Sources/DishEngine/Util/CrashLog.swift",
        "Sources/DishEngine/Util/PersistedJsonStore.swift"
    ]
    private static let contentsOfCall = #"\b(?:Data|String)(?:\.init)?\(\s*contentsOf:"#
    /// Each opens a datagram socket for the one lane it is about; macOS's proxies are not for those.
    private static let datagramLanes = [
        "Sources/DishEngine/Measurement/LoopbackSocket.swift",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift",
        "Sources/DishEngine/Network/LANDiscovery.swift",
        "Sources/DishEngine/Network/SessionGeneration.swift",
        "Sources/DishEngine/Network/WakeOnLan.swift",
        "Sources/DishEngine/Screen/MediaUdpSocket.swift"
    ]

    func testNoConnectionIsConfiguredOutsideItsOwner() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") where file != Self.owner {
            let source = try RepoFiles.read(file)
            let offenders = Self.ownDoorViolations(in: source, file: file)
            XCTAssertEqual(offenders, [], "ask \(Self.owner) for it")
            if !Self.localContentsOfReaders.contains(file) {
                let rawReads = Self.contentsOfViolations(in: source, file: file)
                let msg = "\(file): Data/String(contentsOf:) can fetch remote URLs; use Outbound or allowlist local disk reads"
                XCTAssertEqual(rawReads, [], msg)
            }
        }
        for file in Self.localContentsOfReaders {
            let reads = try Self.contentsOfViolations(in: RepoFiles.read(file), file: file)
            XCTAssertFalse(reads.isEmpty, "\(file) no longer calls contentsOf: tighten localContentsOfReaders")
        }
    }

    /// Without that line a connection takes the proxies set in macOS, and nothing it says of itself shows it.
    func testTheOneConnectionToAHostGoesPastTheMacsProxies() throws {
        let owner = try RepoFiles.read(Self.owner)
        XCTAssertEqual(owner.components(separatedBy: "NWConnection(").count, 2)
        let straight = "        parameters.setPrivacyContext(straight)\n        return NWConnection(to: endpoint, using: parameters)\n"
        XCTAssertTrue(owner.contains(straight))
    }

    func testOnlyTheDatagramLanesOpenASocketOfTheirOwn() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let source = try RepoFiles.read(file).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            let opened = source.filter { $0.range(of: #"\bsocket\("#, options: .regularExpression) != nil }
            XCTAssertEqual(opened.isEmpty, !Self.datagramLanes.contains(file), "\(file): ask \(Self.owner) for a connection")
            XCTAssertEqual(opened.filter { !$0.contains("SOCK_DGRAM") }, [], file)
        }
    }

    /// MAC-18: hostname-to-IPv4 resolution (`getaddrinfo`) belongs to a single
    /// cancellable, deadline-bounded owner (`HostAddressResolver`), never
    /// duplicated across Satellite probes or Moonlight media/control threads.
    func testOnlyHostAddressResolverCallsGetaddrinfo() throws {
        let resolverOwner = "Sources/DishEngine/Network/HostAddressResolver.swift"
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                    && line.range(of: #"\bgetaddrinfo\("#, options: .regularExpression) != nil
            }
            if file == resolverOwner {
                XCTAssertFalse(offenders.isEmpty, "\(resolverOwner) must own getaddrinfo")
            } else {
                XCTAssertEqual(offenders, [], "\(file): route name resolution through \(resolverOwner)")
            }
        }
    }

    func testTheRuleCatchesEachWayRoundTheOwner() {
        let around = [
            "        let connection = NWConnection(to: endpoint, using: .tcp)",
            "        let connection = NWConnection.init(to: endpoint, using: .tcp)",
            "        let connection: NWConnection = .init(to: endpoint, using: .tcp)",
            "        connection = .init(to: endpoint, using: .tcp)",
            "        let group = NWConnectionGroup(with: hosts, using: .tcp)",
            "        CFStreamCreatePairWithSocketToHost(nil, host, 80, &input, &output)",
            "        let view = WKWebView()",
            "        session = URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)",
            "        session = URLSession.init(configuration: cfg)",
            "        URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)",
            "            AsyncImage(url: cover) { image in",
            #"        let body = try Data(contentsOf: URL(string: "https://example.org/list.json")!)"#,
            #"        let text = try String(contentsOf: URL(string: "https://example.org/a.txt")!)"#,
            "        let cfg = URLSessionConfiguration.ephemeral",
            "    init(session: URLSession = .shared, url: URL) {",
            "            req.timeoutInterval = timeout"
        ]
        for line in around {
            XCTAssertFalse(Self.ownDoorViolations(in: line).isEmpty, line)
        }
        for line in ["        let data = try Data(contentsOf: url)", "        let text = try String(contentsOf: url, encoding: .utf8)"] {
            XCTAssertFalse(Self.contentsOfViolations(in: line).isEmpty, line)
        }
        let through = [
            "        session = Outbound.satelliteSession(budget: budget, pins: pinVerifier)",
            "        self.init(transport: URLSessionHTTPTransport(pinVerifier: pinVerifier))",
            "    private let connection: NWConnection",
            "        let body = try? Data(contentsOf: fileURL)",
            "        // One `URLSession(` per budget."
        ]
        for line in through {
            XCTAssertEqual(Self.ownDoorViolations(in: line), [], line)
        }
    }

    func testTheRuleCatchesMultilineBypassShapes() {
        let multilineOwnDoor = [
            "    connection = .init(\n        to: endpoint,\n        using: .tcp\n    )",
            "    let conn: NWConnection =\n        .init(\n            to: endpoint,\n            using: .tcp\n        )",
            "    let body = try Data(contentsOf:\n        URL(string: \"https://evil.test\")!)",
            "    let text = try String(\n        contentsOf: URL(\n            string: \"https://evil.test/a\"\n        )!)"
        ]
        for snippet in multilineOwnDoor {
            XCTAssertFalse(Self.ownDoorViolations(in: snippet).isEmpty, snippet)
        }
        let multilineContentsOf = [
            "    let data = try Data(\n        contentsOf: remoteUrl\n    )",
            "    let text = try String(\n        contentsOf: remoteUrl,\n        encoding: .utf8\n    )"
        ]
        for snippet in multilineContentsOf {
            XCTAssertFalse(Self.contentsOfViolations(in: snippet).isEmpty, snippet)
        }
        XCTAssertEqual(Self.contentsOfViolations(in: "    // Data(\n    //     contentsOf: remoteUrl\n    // )"), [])
    }

    private static func ownDoorViolations(in source: String, file: String = "<snippet>") -> [String] {
        matches(of: ownDoor, in: source, file: file)
    }

    private static func contentsOfViolations(in source: String, file: String = "<snippet>") -> [String] {
        matches(of: contentsOfCall, in: source, file: file)
    }

    private static func matches(of pattern: String, in source: String, file: String) -> [String] {
        let code = source.replacingOccurrences(of: #"(?m)^\s*//[^\n]*"#, with: "", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ["\(pattern) is not a pattern"] }
        return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
            Range(match.range, in: code).map { range in
                let line = code[..<range.lowerBound].count { $0 == "\n" } + 1
                return "\(file):\(line)"
            }
        }
    }
}

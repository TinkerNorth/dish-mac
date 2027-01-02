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
        #"\b(?:NWConnection|URLSession)(?:\.init)?\(|\b(?:NWConnection|URLSession)\?? = \.init\("#,
        #"\bNWConnectionGroup\b|\bnw_connection_create|\bCFStreamCreatePair|\bgetStreamsToHost\b|\bNSURLConnection\b"#,
        #"URLSessionConfiguration|\bURLSession(?: =)? ?\.shared|\btimeoutInterval\b"#,
        #"\bAsyncImage\b|\bcontentsOf: [^\n]*(?:URL\(string:|https?:)"#
    ].joined(separator: "|")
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
            let offenders = try RepoFiles.offendingLines(in: file, where: Self.opensADoorOfItsOwn)
            XCTAssertEqual(offenders, [], "ask \(Self.owner) for it")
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
            "        let group = NWConnectionGroup(with: hosts, using: .tcp)",
            "        CFStreamCreatePairWithSocketToHost(nil, host, 80, &input, &output)",
            "        session = URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)",
            "        session = URLSession.init(configuration: cfg)",
            "        URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)",
            "            AsyncImage(url: cover) { image in",
            #"        let body = try Data(contentsOf: URL(string: "https://example.org/list.json")!)"#,
            "        let cfg = URLSessionConfiguration.ephemeral",
            "    init(session: URLSession = .shared, url: URL) {",
            "            req.timeoutInterval = timeout"
        ]
        for line in around {
            XCTAssertTrue(Self.opensADoorOfItsOwn(line), line)
        }
        let through = [
            "        session = Outbound.satelliteSession(budget: budget, pins: pinVerifier)",
            "        self.init(transport: URLSessionHTTPTransport(pinVerifier: pinVerifier))",
            "    private let connection: NWConnection",
            "        let body = try? Data(contentsOf: fileURL)",
            "        // One `URLSession(` per budget."
        ]
        for line in through {
            XCTAssertFalse(Self.opensADoorOfItsOwn(line), line)
        }
    }

    private static func opensADoorOfItsOwn(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.range(of: ownDoor, options: .regularExpression) != nil
    }
}

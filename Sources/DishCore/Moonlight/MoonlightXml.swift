// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// What a Moonlight host answers over HTTP: XML with a `<root>` whose
// attributes carry the host's own verdict. A host says no in the body, not in
// the status line: a second /launch is answered HTTP 200 with
// `status_code="400"` and "An app is already running on this host". Read the
// root first. External entities are never resolved; the input is the network.

import Foundation

/// The root element's verdict. No `status_code` at all reads as success,
/// which is how a plain host (Wolf's /applist) answers; one that is not a
/// number reads as failure, because a garbled answer is not a yes.
public struct MoonlightStatus: Equatable, Sendable {
    public static let defaultOk = 200
    public static let unreadable = -1

    public var code: Int
    public var message: String
    public var resume: Bool

    public init(code: Int, message: String, resume: Bool) {
        self.code = code
        self.message = message
        self.resume = resume
    }

    public var ok: Bool {
        (200 ... 299).contains(code)
    }

    /// The host already runs an app: /resume it when `resume`, else /cancel.
    public var appAlreadyRunning: Bool {
        !ok && message.lowercased().contains("already running")
    }
}

public struct MoonlightServerInfo: Equatable, Sendable {
    public var hostname: String
    public var uniqueId: String
    public var pairStatus: Int
    public var currentGame: Int
    public var state: String
    public var httpsPort: UInt16?
    public var externalPort: UInt16?
    public var mac: String?
    public var localIp: String?
    public var appVersion: String?
    public var gfeVersion: String?
    public var serverCodecModeSupport: UInt32
    public var vendor: MoonlightVendorKind
    public var supportsVirtualDisplay: Bool
    public var supportsOtpPair: Bool
    public var permissions: UInt32?
    public var adminWebPort: UInt16?

    public init(
        hostname: String,
        uniqueId: String,
        pairStatus: Int,
        currentGame: Int,
        state: String,
        httpsPort: UInt16? = nil,
        externalPort: UInt16? = nil,
        mac: String? = nil,
        localIp: String? = nil,
        appVersion: String? = nil,
        gfeVersion: String? = nil,
        serverCodecModeSupport: UInt32 = MoonlightCodecSupportFlags.h264,
        vendor: MoonlightVendorKind = .sunshine,
        supportsVirtualDisplay: Bool = false,
        supportsOtpPair: Bool = false,
        permissions: UInt32? = nil,
        adminWebPort: UInt16? = nil
    ) {
        self.hostname = hostname
        self.uniqueId = uniqueId
        self.pairStatus = pairStatus
        self.currentGame = currentGame
        self.state = state
        self.httpsPort = httpsPort
        self.externalPort = externalPort
        self.mac = mac
        self.localIp = localIp
        self.appVersion = appVersion
        self.gfeVersion = gfeVersion
        self.serverCodecModeSupport = serverCodecModeSupport
        self.vendor = vendor
        self.supportsVirtualDisplay = supportsVirtualDisplay
        self.supportsOtpPair = supportsOtpPair
        self.permissions = permissions
        self.adminWebPort = adminWebPort
    }

    public var paired: Bool {
        pairStatus == 1
    }

    public var busy: Bool {
        currentGame != 0 || state.hasSuffix("SERVER_BUSY")
    }

    public var supportsHevc: Bool {
        (serverCodecModeSupport & MoonlightCodecSupportFlags.hevc) != 0
    }

    public var supportsAv1: Bool {
        (serverCodecModeSupport & MoonlightCodecSupportFlags.av1Main8) != 0
    }

    public var supportsHdr10: Bool {
        (serverCodecModeSupport & (MoonlightCodecSupportFlags.hevcMain10 | MoonlightCodecSupportFlags.av1Main10)) != 0
    }

    public var supportsChroma444: Bool {
        let mask = MoonlightCodecSupportFlags.h264High8YUV444
            | MoonlightCodecSupportFlags.hevcRext8YUV444
            | MoonlightCodecSupportFlags.hevcRext10YUV444
            | MoonlightCodecSupportFlags.av1High8YUV444
            | MoonlightCodecSupportFlags.av1High10YUV444
        return (serverCodecModeSupport & mask) != 0
    }

    /// True when Apollo/Vibepollo granted a view-only role without input permission.
    public var isViewOnlyPermissions: Bool {
        guard let permissions else { return false }
        return (permissions & ApolloPermissionFlags.allInput) == 0
    }
}

public struct MoonlightPairReply: Equatable, Sendable {
    public var paired: Bool
    public var plainCert: String?
    public var challengeResponse: String?
    public var pairingSecret: String?
    public var statusMessage: String?
}

public struct MoonlightApp: Equatable, Sendable {
    public var id: String
    public var title: String
    public var hdrSupported: Bool

    public init(id: String, title: String, hdrSupported: Bool = false) {
        self.id = id
        self.title = title
        self.hdrSupported = hdrSupported
    }
}

/// A /launch or /resume that the host accepted: the RTSP address it named.
public struct MoonlightLaunchReply: Equatable, Sendable {
    public var gameSession: Int
    public var sessionUrl: String?

    public var launched: Bool {
        gameSession != 0
    }

    /// The port in `rtsp://host:port`; the protocol's default when the URL names none.
    public var rtspPort: UInt16 {
        guard let url = sessionUrl, let port = URLComponents(string: url)?.port, (1 ... 65535).contains(port) else {
            return MoonlightProtocol.defaultRtspPort
        }
        return UInt16(port)
    }
}

public enum MoonlightXml {
    public static func status(_ xml: String) -> MoonlightStatus? {
        guard let root = XmlElement.root(of: xml) else { return nil }
        let code: Int = if let named = root.attributes["status_code"] {
            Int(named) ?? MoonlightStatus.unreadable
        } else {
            MoonlightStatus.defaultOk
        }
        return MoonlightStatus(code: code, message: root.attributes["status_message"] ?? "", resume: root.int("resume") == 1)
    }

    public static func serverInfo(_ xml: String) -> MoonlightServerInfo? {
        guard let root = XmlElement.root(of: xml) else { return nil }
        let hostname = root.text("hostname") ?? ""
        let appVersion = root.text("appversion")
        let gfeVersion = root.text("GfeVersion")
        let serverVersion = root.text("ServerVersion") ?? root.text("version")
        let codecSupport = root.uint32("ServerCodecModeSupport") ?? MoonlightCodecSupportFlags.h264
        let hasVda = root.int("VirtualDisplay") == 1 || root.text("SudoVDA") != nil || root.int("virtual_display") == 1
        let hasOtp = root.int("OtpPair") == 1 || root.text("otp") != nil
        let permissions = root.uint32("Permission")
        let hasPunktfunk = root.text("Punktfunk") != nil || root.text("PyroWave") != nil
        let vendor = MoonlightVendorDetector.detect(
            appVersion: appVersion,
            gfeVersion: gfeVersion,
            serverVersion: serverVersion,
            hostname: hostname,
            hasVirtualDisplayMarker: hasVda,
            hasOtpMarker: hasOtp,
            hasPermissionMarker: permissions != nil,
            hasPunktfunkMarker: hasPunktfunk
        )
        return MoonlightServerInfo(
            hostname: hostname,
            uniqueId: root.text("uniqueid") ?? "",
            pairStatus: root.int("PairStatus") ?? 0,
            currentGame: root.int("currentgame") ?? 0,
            state: root.text("state") ?? "",
            httpsPort: root.port("HttpsPort"),
            externalPort: root.port("ExternalPort"),
            mac: root.text("mac"),
            localIp: root.text("LocalIP"),
            appVersion: appVersion,
            gfeVersion: gfeVersion,
            serverCodecModeSupport: codecSupport,
            vendor: vendor,
            supportsVirtualDisplay: hasVda || vendor.supportsApolloExtensions,
            supportsOtpPair: hasOtp || vendor.supportsApolloExtensions,
            permissions: permissions,
            adminWebPort: root.port("WebPort") ?? vendor.defaultAdminWebPort
        )
    }

    public static func pairReply(_ xml: String) -> MoonlightPairReply? {
        guard let root = XmlElement.root(of: xml) else { return nil }
        return MoonlightPairReply(
            paired: root.int("paired") == 1,
            plainCert: root.text("plaincert"),
            challengeResponse: root.text("challengeresponse"),
            pairingSecret: root.text("pairingsecret"),
            statusMessage: root.attributes["status_message"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Every `<App>` with an `<ID>`; the title may be empty.
    public static func appList(_ xml: String) -> [MoonlightApp] {
        guard let root = XmlElement.root(of: xml) else { return [] }
        return root.descendants(named: "App").compactMap { app in
            app.text("ID").map { MoonlightApp(id: $0, title: app.text("AppTitle") ?? "", hdrSupported: app.int("IsHdrSupported") == 1) }
        }
    }

    public static func launchReply(_ xml: String) -> MoonlightLaunchReply? {
        guard let root = XmlElement.root(of: xml) else { return nil }
        return MoonlightLaunchReply(gameSession: root.int("gamesession") ?? 0, sessionUrl: root.text("sessionUrl0"))
    }
}

/// A tree of elements with their attributes and text, built by Foundation's
/// parser with external entities off.
final class XmlElement {
    let name: String
    let attributes: [String: String]
    private(set) var characters = ""
    private(set) var children: [XmlElement] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    static func root(of xml: String) -> XmlElement? {
        let builder = XmlTreeBuilder()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse() else { return nil }
        return builder.root
    }

    func append(child: XmlElement) {
        children.append(child)
    }

    func append(text: String) {
        characters += text
    }

    /// The first descendant with this name, depth first, as a host's DOM lookup finds it.
    func descendants(named name: String) -> [XmlElement] {
        children.flatMap { child in (child.name == name ? [child] : []) + child.descendants(named: name) }
    }

    /// The trimmed text of the first descendant with this name; nil when absent or empty.
    func text(_ name: String) -> String? {
        guard let value = descendants(named: name).first?.characters.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    func int(_ name: String) -> Int? {
        text(name).flatMap(Int.init)
    }

    func uint32(_ name: String) -> UInt32? {
        guard let raw = text(name) else { return nil }
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            return UInt32(raw.dropFirst(2), radix: 16)
        }
        return UInt32(raw)
    }

    func port(_ name: String) -> UInt16? {
        int(name).flatMap { (1 ... 65535).contains($0) ? UInt16($0) : nil }
    }
}

private final class XmlTreeBuilder: NSObject, XMLParserDelegate {
    private(set) var root: XmlElement?
    private var stack: [XmlElement] = []

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        let element = XmlElement(name: name, attributes: attributes)
        if let parent = stack.last {
            parent.append(child: element)
        } else {
            root = element
        }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        stack.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.append(text: string)
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        stack.last?.append(text: String(bytes: block, encoding: .utf8) ?? "")
    }
}

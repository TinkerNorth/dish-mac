// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A test stays on the machine it runs on and off what that machine's user owns: their settings,
/// their login keychain, their files, the network they sit on, the controller in their hand. The product
/// names those in its composition root alone, so leaving an argument out never reaches them by default.
final class TestIsolationTests: XCTestCase {

    private static let usersOwn = [
        #"UserDefaults\.standard|UserDefaults = \.standard|defaults: \.standard"#,
        #"\bkeychain:\s*(?:nil|\.none)\b|\bIOKitMac(?:\.init)?\("#,
        #"CrashLog\.standard\(\)|(?:Cache|Store)(?: =|:|\?\?)? ?\.live\(\)"#,
        #"(?:DiscoveryPaths(?: = )?|discovery: )\.live\b|SystemWakePacketSender(?:\.init)?\("#,
        #"(?:releaseManifestGateway|controllerDbClient)\(\)|AppContainer\(\s*lifecycle:"#
    ].joined(separator: "|")
    /// What not even the composition root may say: a parameter that falls back on the user's own.
    private static let fallback = [
        #"UserDefaults = \.standard|DiscoveryPaths = \.live|\bKeyStore = Keychain"#,
        #"SecKeychain\?\s*=\s*(?:nil|\.none)|WakePacketSending = System"#
    ].joined(separator: "|")
    private static let compositionRoot = [
        "Sources/Dish/DishApp.swift",
        "Sources/DishEngine/AppContainer.swift",
        "Sources/DishEngine/Adapters/AppContainerAdapters.swift"
    ]

    private static let hardwareTypeNames = [
        "IOKitHidPadReader", "IOKitHidReportCapture", "IOKitHidCensus", "IOKitUsbDescriptorReader",
        "IOKitWakeInhibitor", "IOKitClamshellState", "IOUSBHostXusbBus",
        "CoreAudioPorts", "CoreAudioOutputInfoProvider",
        "ScreenOutputRouteMonitor", "SystemHardwareCapabilitiesProvider"
    ].joined(separator: "|")
    /// The Mac's own pads, sound, microphone, lid, display and battery, by every name the engine has for them.
    private static let hardware = [
        #"\b(?:"# + hardwareTypeNames + #")(?:\.init)?\("#,
        #":\s*(?:"# + hardwareTypeNames + #")\??\s*=\s*\.init\("#,
        #"GCController\.controllers\(\)|(?<!func )\bliveHostBattery\b"#,
        #"NotificationCenter\.default[^\n]*GCController|(?:news|controllerNews)(?: =|:) (?:NotificationCenter(?: = )?)?\.default"#,
        #"\bCoreAudioDeviceCatalog\.|MicPermissionGate\.system\("#,
        #"\bScreenAudioOutputUnit(?:\.init)?\(|\bScreenAudioOutputUnit\.(?:probe|current)|ScreenAudioPlayer\.onThisMac"#
    ].joined(separator: "|")
    /// Raw Apple hardware calls allowed only in their dedicated engine adapters or `realEdges` suites.
    private static let rawAppleHardware = #"\b(?:IOHIDManagerCreate|AVCaptureDevice|IOPMAssertionCreateWithName)\b"#
    private static let rawAppleHardwareOwners: Set = [
        "Sources/DishEngine/Audio/MicPermission.swift",
        "Sources/DishEngine/Input/HidDeviceCensus.swift",
        "Sources/DishEngine/Input/HidPadReader.swift",
        "Sources/DishEngine/Input/HidReportCapture.swift",
        "Sources/DishEngine/Util/WakeInhibitor.swift"
    ]
    /// Where macOS announces controllers. The app's windows listen there too; the engine has no other use for it.
    private static let announcements = #"NotificationCenter(?: = )?\.default"#
    /// Named by the app's own `init`, and by the adapters of the screen's sound.
    private static let hardwareRoot = [
        "Sources/DishEngine/AppContainer.swift",
        "Sources/DishEngine/Screen/ScreenHardwareAdapters.swift"
    ]
    /// The suites that are there to try the real thing: they read it, or hold it for a moment and let go.
    private static let realEdges = [
        "Tests/DishEngineTests/AudioUnitsTests.swift",
        "Tests/DishEngineTests/ClamshellStateTests.swift",
        "Tests/DishEngineTests/ControllerDb/DescriptorFingerprintTests.swift",
        "Tests/DishEngineTests/IOKitWakeInhibitorTests.swift",
        "Tests/DishEngineTests/SwitchProLiveTests.swift",
        "Tests/DishEngineTests/XusbLiveTests.swift"
    ]

    /// The one maker of a test's settings, which also takes them away.
    private static let settingsMaker = "Tests/Support/DishKernelProbes/ScratchDefaults.swift"
    private static let ownSettings = #"UserDefaults\??(?: = )?(?:\.init)?\(|\.init\(suiteName:"#
    /// What the app's windows may say, and a test may not: a copy lands in the user's clipboard.
    private static let clipboard = #"NSPasteboard\.general"#

    /// Every spelling that puts a test on the network this Mac is on.
    private static let network = [
        #"NWBrowser\(|NWListener\(service|DNSServiceRegister\(|URLSession\.shared"#,
        #"BonjourScan\.(?:discover|resolveServiceEndpoint)\(|(?:Mdns|Punktfunk|Moonlight)(?:Browser|Discovery)\.\w+\("#,
        #"LocalNetworkProbe\.defaultGateway|WakeOnLan\.send\(|LANDiscovery\.defaultPort"#,
        #"LANDiscovery\.discover(?:Async)?\((?:[^)]*\b9879\b[^)]*|(?!\s*port:)[^)]*)\)"#
    ].joined(separator: "|")
    /// The one deliberate exception runs only under `scripts/e2e_local.sh`, against a satellite it starts itself.
    private static let satelliteDriver = "Tests/DishEngineTests/IntegrationLiveSatelliteE2ETests.swift"

    private var testFiles: [String] {
        RepoFiles.swiftFiles(under: "Tests").filter { !$0.hasPrefix("Tests/ArchitectureTests/") }
    }

    func testNoTestNamesWhatTheUserOwns() throws {
        for file in testFiles {
            let owned = Self.usersOwn + "|" + Self.clipboard
            XCTAssertEqual(try Self.matches(of: owned, in: RepoFiles.read(file)), [], "\(file): hand it one of its own")
        }
    }

    /// A domain a test makes by hand is a file in `~/Library/Preferences` for good, unless it remembers.
    func testATestsSettingsComeFromTheMakerThatRemovesThem() throws {
        for file in testFiles where file != Self.settingsMaker {
            XCTAssertEqual(try Self.matches(of: Self.ownSettings, in: RepoFiles.read(file)), [], "\(file): call makeDefaults()")
        }
        XCTAssertNotEqual(try Self.matches(of: Self.ownSettings, in: RepoFiles.read(Self.settingsMaker)), [], "the maker moved")
    }

    func testTheProductNamesWhatTheUserOwnsInItsCompositionRootAlone() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let refused = Self.compositionRoot.contains(file) ? Self.fallback : Self.usersOwn + "|" + Self.fallback
            XCTAssertEqual(try Self.matches(of: refused, in: RepoFiles.read(file)), [], "\(file): take it as an argument")
        }
    }

    func testOnlyTheSuitesThatTryTheHardwareNameIt() throws {
        let disallowed = Self.hardware + "|" + Self.rawAppleHardware
        for file in testFiles where !Self.realEdges.contains(file) {
            XCTAssertEqual(try Self.matches(of: disallowed, in: RepoFiles.read(file)), [], "\(file): start from HostHardware.none")
        }
        for file in Self.realEdges {
            XCTAssertNotEqual(try Self.matches(of: disallowed, in: RepoFiles.read(file)), [], "\(file) tries none: take it off the list")
        }
    }

    func testTheProductNamesTheHardwareInItsCompositionRootAlone() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") where !Self.hardwareRoot.contains(file) {
            let refused = file.hasPrefix("Sources/DishEngine/") ? Self.hardware + "|" + Self.announcements : Self.hardware
            XCTAssertEqual(try Self.matches(of: refused, in: RepoFiles.read(file)), [], "\(file): take it as an argument")
        }
        for file in RepoFiles.swiftFiles(under: "Sources") where !Self.rawAppleHardwareOwners.contains(file) {
            XCTAssertEqual(
                try Self.matches(of: Self.rawAppleHardware, in: RepoFiles.read(file)),
                [],
                "\(file): raw Apple hardware APIs belong only in their dedicated adapter"
            )
        }
        let root = try RepoFiles.read(Self.hardwareRoot[0])
        XCTAssertEqual(Self.matches(of: #"HostHardware\.live"#, in: root).count, 1, "the app has its hardware")
        XCTAssertTrue(root.contains("private extension HostHardware {\n    static var live:"), "and nobody else can ask for it")
    }

    /// MAC-26 / R6: test-only inert stand-ins stay out of production targets, and
    /// screen types take the narrow `ScreenHardware` port instead of `HostHardware`.
    func testProductionSourcesContainNoInertHardwareStandInsAndScreenTypesTakeNarrowPort() throws {
        let inertNames = [
            "WakePacketSender", "AudioPorts", "HidCensus", "HidPadReader", "HidReportCapture",
            "UsbDescriptorReader", "SoundOutput", "Decoders", "OutputRouteMonitor", "ClamshellState", "WakeInhibitor"
        ].joined(separator: "|")
        let inertPattern = #"\b(?:Inert(?:"# + inertNames + #")|HostHardware\.none|ScreenAudioPlayer\.silent)\b"#
        for file in RepoFiles.swiftFiles(under: "Sources") {
            XCTAssertEqual(
                try Self.matches(of: inertPattern, in: RepoFiles.read(file)),
                [],
                "\(file): test-only inert hardware stand-ins belong in Tests/DishEngineTests/Support"
            )
        }
        for screenFile in [
            "Sources/DishEngine/Screen/ScreenCoordinator.swift",
            "Sources/DishEngine/Screen/ScreenSessionDriver.swift",
            "Sources/DishEngine/Screen/ScreenMediaLifecycleHost.swift"
        ] {
            let source = try RepoFiles.read(screenFile)
            XCTAssertFalse(source.contains("HostHardware"), "\(screenFile) must take ScreenHardware, not the 13-member HostHardware bag")
            XCTAssertTrue(source.contains("ScreenHardware"), "\(screenFile) must take ScreenHardware")
        }
    }

    func testATestOnTheNetworkRunsOnlyWhereItIsAskedFor() throws {
        for file in testFiles where file != Self.satelliteDriver {
            XCTAssertEqual(try Self.unfenced(RepoFiles.read(file)), [], "\(file): call requireLiveNetwork() first")
        }
        XCTAssertTrue(try RepoFiles.read(".github/workflows/macos-ci.yml").contains("DISH_LIVE_NETWORK: \"1\""), "CI runs them")
        XCTAssertFalse(try RepoFiles.read("scripts/ci-local.sh").contains("DISH_LIVE_NETWORK"), "a developer's Mac does not")
    }

    /// What no pattern can see is a connection to an address a test names; every lane runs its tests where
    /// there is no such connection, and only the live shard and the satellite driver outside.
    func testEveryLaneRunsItsTestsInTheSandbox() throws {
        var outside: [String] = []
        for folder in ["scripts", ".github/workflows"] {
            for name in try FileManager.default.contentsOfDirectory(atPath: RepoFiles.url(folder).path) where !name.hasSuffix(".py") {
                let lines = try RepoFiles.read("\(folder)/\(name)").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                outside += lines.filter { !$0.hasPrefix("#") && Self.runsTests($0) }.map { "\(name): \($0)" }
            }
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: RepoFiles.root.path) where name.hasSuffix(".sh") {
            let lines = try RepoFiles.read(name).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            outside += lines.filter { !$0.hasPrefix("#") && Self.runsTests($0) }.map { "\(name): \($0)" }
        }
        XCTAssertEqual(outside.sorted(), [
            #"build-and-test.sh: xcrun xctest "$@""#,
            "e2e_local.sh: swift test --filter IntegrationLiveSatelliteE2ETests --disable-index-store"
        ])
        for line in [
            "swift test",
            "swift test --skip-build --filter LockLawTests",
            "run: swift test && echo green",
            "xcodebuild test -scheme Dish",
            "xcodebuild test-without-building -xctestrun foo"
        ] {
            XCTAssertTrue(Self.runsTests(line), line)
        }
        for line in ["scripts/sandboxed.sh swift test --skip-build --disable-sandbox", "swift test list --skip-build"] {
            XCTAssertFalse(Self.runsTests(line), line)
        }
    }

    /// The lanes list and run XCTest classes; a Swift Testing suite would be built and never run.
    func testEveryTestIsOneTheLanesRun() throws {
        for file in RepoFiles.swiftFiles(under: "Tests") {
            XCTAssertFalse(try RepoFiles.imports(of: RepoFiles.read(file)).contains("Testing"), file)
        }
        XCTAssertTrue(RepoFiles.imports(of: "@preconcurrency import Testing\n").contains("Testing"))
        XCTAssertTrue(RepoFiles.imports(of: "internal import Testing\n").contains("Testing"))
        XCTAssertTrue(RepoFiles.imports(of: "@_spi(Private) import Testing\n").contains("Testing"))
        XCTAssertTrue(RepoFiles.imports(of: "/* note */ import Testing\n").contains("Testing"))
    }

    func testTheSandboxKeepsATestOnThisMacAndOffWhatItsUserOwns() throws {
        let script = try RepoFiles.read("scripts/sandboxed.sh")
        XCTAssertEqual(Self.matches(of: "(?m)^must_refuse .*", in: script).count, 2, "it proves that it refuses before it runs anything")
        let sandbox = try RepoFiles.read("scripts/this-mac.sb")
        XCTAssertEqual(Self.sandboxViolations(in: sandbox), [])
        let weakened = sandbox + "\n(allow file-read-data (subpath (string-append (param \"HOME\") \"/Library/Keychains\")))\n"
        XCTAssertFalse(Self.sandboxViolations(in: weakened).isEmpty, "an allow after a deny must fail the sandbox guard")
        let commentedOut = sandbox.replacingOccurrences(
            of: #"(deny network-outbound (remote ip "*:*"))"#,
            with: #"; (deny network-outbound (remote ip "*:*"))"#
        )
        XCTAssertFalse(Self.sandboxViolations(in: commentedOut).isEmpty, "commented-out deny rule must fail sandbox guard")
    }

    func testTheRulesCatchADefaultALiveArgumentAndAnUnfencedBrowse() {
        let reaching = [
            "    init(defaults: UserDefaults = .standard) {",
            "        let store = ConnectionStore(defaults: defaults, keyStore: KeychainKeyStore(keychain: nil))",
            "        let store = ConnectionStore(defaults: defaults, keyStore: KeychainKeyStore(keychain: .none))",
            "        MoonlightIdentityStore.loadOrCreate(keychain: nil, now: now)",
            "        MoonlightIdentityStore.loadOrCreate(keychain: .none, now: now)",
            "        discovery: WifiConnectionManager.DiscoveryPaths = .live,",
            "            libraryMetadataStore: .live(),",
            "        AppContainer(\n            lifecycle: .none,"
        ]
        for text in reaching {
            XCTAssertNotEqual(Self.matches(of: Self.usersOwn, in: text), [], text)
        }
        for text in ["        defaults: UserDefaults = .standard,", "    static func remove(keychain: SecKeychain? = nil) -> Bool {"] {
            XCTAssertNotEqual(Self.matches(of: Self.fallback, in: text), [], text)
        }
        for text in ["let own: UserDefaults = .init(suiteName: name)", "UserDefaults(suiteName: name)", "own: UserDefaults? = .init()"] {
            XCTAssertNotEqual(Self.matches(of: Self.ownSettings, in: text), [], text)
        }
        XCTAssertEqual(Self.matches(of: Self.fallback, in: "        let defaults = UserDefaults.standard"), [])
        for text in ["KeychainKeyStore(keychain: file)", "MoonlightIdentityStore.loadOrCreate(keychain: file)", "AppContainer(store: s,"] {
            XCTAssertEqual(Self.matches(of: Self.usersOwn, in: text), [], text)
        }
        let fenced = "    func testOne() throws {\n        try requireLiveNetwork()\n        BonjourScan.discover(\n    }\n"
        let bare = "    func testTwo() async {\n        LANDiscovery.discoverAsync(port: LANDiscovery.defaultPort)\n    }\n"
        let barePort = "func testThree() async {\n  _ = LANDiscovery.discover(\n    port: 9879,\n    timeoutMs: 1000\n  )\n}\n"
        let bareDefault = "func testFour() async {\n  _ = await LANDiscovery.discoverAsync(\n    timeoutMs: 1000\n  )\n}\n"
        let ephemeral = "func testFive() async {\n  _ = await LANDiscovery.discoverAsync(\n    port: port,\n    timeoutMs: 4000\n  )\n}\n"
        XCTAssertEqual(Self.unfenced(fenced), [])
        XCTAssertEqual(Self.unfenced(ephemeral), [])
        XCTAssertEqual(Self.unfenced(fenced + bare).count, 1, "one test's fence is not another's")
        XCTAssertEqual(Self.unfenced(barePort).count, 1, "multiline hardcoded port 9879 is caught")
        XCTAssertEqual(Self.unfenced(bareDefault).count, 1, "multiline omitted port default is caught")
        XCTAssertEqual(Self.unfenced("    func testSix() async {\n        _ = await LANDiscovery.discoverAsync()\n    }\n").count, 1)
    }

    func testTheHardwareRuleKnowsEverySpelling() {
        let reaching = [
            "connected: [GCController] = GCController.controllers(),", "hostBattery: @escaping () -> PadBattery = liveHostBattery,",
            "NotificationCenter.default.post(name: .GCControllerDidConnect, object: pad)", "controllerInput(news: .default)",
            "$0.controllerNews = .default", "controllerInput(news: NotificationCenter.default)", "news: NotificationCenter = .default) {",
            "inhibitor: any WakeInhibitor = IOKitWakeInhibitor(),", "let p: CoreAudioPorts = .init()", "let p: CoreAudioPorts? = .init()",
            "init(ports: CoreAudioPorts? = .init()) {", "IOKitHidCensus.init()",
            "opt.clamshell ?? IOKitClamshellState()", "census: HidCensusReading = IOKitHidCensus(),", "IOKitUsbDescriptorReader(),",
            "hidPads: IOKitHidPadReader()", "capture: IOKitHidReportCapture()", "XusbPadReader(bus: IOUSBHostXusbBus())",
            "ports: AudioPortFactory = CoreAudioPorts()", "read: @escaping () -> [AudioDeviceFacts] = CoreAudioDeviceCatalog.devices",
            "permission: MicPermissionGate.system()", "audioOutputInfo: any AudioOutputInfoProviding = CoreAudioOutputInfoProvider(),",
            "hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider(),", "ScreenAudioOutputUnit(ring: ring)",
            "routeMonitor: any ScreenOutputRouteMonitoring = ScreenOutputRouteMonitor(),", "soundPlayer: ScreenAudioPlayer.onThisMac",
            "ScreenAudioPlayer.onThisMac(channels: 2)", "maxAudioChannels: Int = ScreenAudioOutputUnit.probeMaxOutputChannels()"
        ]
        for text in reaching {
            XCTAssertNotEqual(Self.matches(of: Self.hardware, in: text), [], text)
        }
        let rawHardwareCalls = [
            "IOHIDManagerCreate(kCFAllocatorDefault, 0)",
            "AVCaptureDevice.authorizationStatus(for: .audio)",
            "IOPMAssertionCreateWithName("
        ]
        for raw in rawHardwareCalls {
            XCTAssertNotEqual(Self.matches(of: Self.rawAppleHardware, in: raw), [], raw)
        }
        for text in ["let center = NotificationCenter.default", "news: NotificationCenter = .default,"] {
            XCTAssertNotEqual(Self.matches(of: Self.announcements, in: text), [], text)
        }
        for text in ["GCController.withExtendedGamepad()", "IOKitWakeInhibitor.assertionType(for: .none)", "HostHardware.none"] {
            XCTAssertEqual(Self.matches(of: Self.hardware, in: text), [], text)
        }
    }
}

private extension TestIsolationTests {

    static func sandboxViolations(in sandbox: String) -> [String] {
        var problems: [String] = []
        let lines = sandbox
            .split(separator: "\n")
            .map { $0.replacingOccurrences(of: #";[^\n]*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let active = lines.joined(separator: "\n")
        let required = [
            #"(deny network-outbound (remote ip "*:*"))"#, "/private/var/run/mDNSResponder", "/Library/Keychains", "/Library/Logs/Dish",
            "/Library/Application Support/Dish", "/Library/Application Support/TinkerNorth", "/Library/Caches/AppArt"
        ]
        for item in required where !active.contains(item) {
            problems.append("missing \(item)")
        }
        let allowedAllowLines: Set = ["(allow default)", #"(allow network-outbound (remote ip "localhost:*"))"#]
        for line in lines where line.hasPrefix("(allow ") && !allowedAllowLines.contains(line) {
            problems.append("unexpected allow rule: \(line)")
        }
        if let firstDeny = lines.firstIndex(where: { $0.hasPrefix("(deny ") }),
           let defaultAllow = lines.firstIndex(of: "(allow default)"),
           defaultAllow > firstDeny
        {
            problems.append("(allow default) appears after a deny rule")
        }
        return problems
    }

    /// A line that starts tests outside the sandbox; one that only lists them, or asks where the coverage goes, starts none.
    static func runsTests(_ line: String) -> Bool {
        let testPattern = [
            #"\b(?:swift test|xcrun xctest|xcodebuild\b[^\n]*\btest(?:-without-building)?)\b"#,
            #"(?! list\b)(?!.*--show-codecov-path)"#
        ].joined()
        return line.range(of: testPattern, options: .regularExpression) != nil
            && !line.contains("scripts/sandboxed.sh ") && !line.hasPrefix("echo ") && !line.hasPrefix("log ")
    }

    static func unfenced(_ source: String) -> [String] {
        members(of: source).filter { !$0.contains("requireLiveNetwork()") }.flatMap { matches(of: network, in: $0) }
    }

    /// Each function and initialiser of `source`, from its own line up to the next one's.
    static func members(of source: String) -> [String] {
        var members = [""]
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.range(of: #"^(?:    )?(?:\w+ )*(?:func \w|init\()"#, options: .regularExpression) != nil {
                members.append("")
            }
            members[members.count - 1] += line + "\n"
        }
        return members
    }

    static func matches(of pattern: String, in source: String) -> [String] {
        let code = source.replacingOccurrences(of: #"(?m)^\s*//.*$"#, with: "", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ["\(pattern) is not a pattern"] }
        return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
            Range(match.range, in: code).map { String(code[$0]) }
        }
    }
}

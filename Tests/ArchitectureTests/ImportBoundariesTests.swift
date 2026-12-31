// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The layering, as the compiler cannot state it: which frameworks each
/// module may import. SwiftPM enforces the module dependency graph; this
/// pins the system frameworks, so the pure core stays pure, the engine stays
/// free of UI, and the UI stays free of IO.
final class ImportBoundariesTests: XCTestCase {

    private struct Layer {
        let directory: String
        let allowed: Set<String>
    }

    private static let layers: [Layer] = [
        // CommonCrypto is Apple's C crypto, pure computation: the AES-ECB
        // block primitive the Moonlight pairing prescribes and CryptoKit lacks.
        Layer(directory: "Sources/DishCore", allowed: ["Foundation", "CryptoKit", "CommonCrypto"]),
        Layer(directory: "Sources/DishKernel", allowed: ["Foundation", "Combine", "Observation"]),
        Layer(directory: "Sources/DishTokens", allowed: ["SwiftUI", "AppKit", "UIKit"]),
        Layer(
            directory: "Sources/DishEngine",
            allowed: [
                "Foundation", "Combine", "Observation", "CryptoKit", "Darwin", "Network", "dnssd", "SystemConfiguration",
                "GameController", "CoreHaptics", "IOKit", "IOUSBHost", "Security", "os", "AudioToolbox", "CoreAudio",
                "AVFoundation", "CoreWLAN", "VideoToolbox", "CoreMedia", "CoreVideo",
                "DishCore", "DishKernel", "DishAtomics"
            ]
        ),
        Layer(directory: "Sources/DishCrashUpload", allowed: ["Foundation", "Sentry", "DishCore", "DishEngine"]),
        Layer(directory: "Sources/DishBench", allowed: ["Foundation", "Darwin", "DishCore", "DishEngine"]),
        Layer(
            directory: "Sources/Dish",
            allowed: [
                "Foundation", "Combine", "Observation", "SwiftUI", "AppKit", "UserNotifications", "ServiceManagement", "AppIntents",
                "MediaPlayer", "Metal", "QuartzCore", "CoreVideo",
                "DishCore", "DishEngine", "DishKernel", "DishCrashUpload", "DishTokens"
            ]
        ),
        Layer(directory: "Tests/Support/DishKernelProbes", allowed: ["Foundation", "Combine", "DishKernel"]),
        Layer(directory: "Tests/Support/DishTestSupport", allowed: ["Foundation", "XCTest", "DishKernelProbes"]),
        Layer(directory: "Tests/Support/LegacyFileKeychain", allowed: ["Foundation", "Security"])
    ]

    func testEveryLayerHasSources() {
        for layer in Self.layers {
            XCTAssertFalse(RepoFiles.swiftFiles(under: layer.directory).isEmpty, "no sources under \(layer.directory)")
        }
    }

    func testEachLayerImportsOnlyItsAllowedModules() throws {
        for layer in Self.layers {
            for file in RepoFiles.swiftFiles(under: layer.directory) {
                let imports = try RepoFiles.imports(of: RepoFiles.read(file))
                let forbidden = imports.filter { !layer.allowed.contains($0) }
                XCTAssertEqual(forbidden, [], "\(file) imports \(forbidden); \(layer.directory) allows \(layer.allowed.sorted())")
            }
        }
    }

    /// A kit component takes values and closures, never the domain: it
    /// imports no first-party module and observes no model, so it can be
    /// drawn from any page's state (the desktops' rule C3).
    func testAKitComponentReadsNoDomain() throws {
        let kit = RepoFiles.swiftFiles(under: "Sources/Dish/UI/Kit")
        XCTAssertFalse(kit.isEmpty, "the kit has components")
        let modelEnvironment = try NSRegularExpression(pattern: #"@Environment\(\s*\w+\.self"#)
        for file in kit {
            let source = try RepoFiles.read(file)
            let imports = RepoFiles.imports(of: source)
            XCTAssertEqual(imports.filter { !["Foundation", "SwiftUI", "DishTokens"].contains($0) }, [], "\(file) reaches past values")
            XCTAssertFalse(source.contains("@EnvironmentObject"), "\(file) observes a model")
            XCTAssertFalse(source.contains("@ObservedObject"), "\(file) observes a model")
            let environment = modelEnvironment.firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
            XCTAssertNil(environment, "\(file) observes an environment store or model")
            XCTAssertFalse(source.contains("@Bindable"), "\(file) binds an observable model")
        }
    }

    func testTheEngineNeverImportsAUIFramework() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/DishEngine") {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("SwiftUI") || imports.contains("AppKit"), "\(file) reaches a UI framework")
        }
    }

    func testTheUILayerDoesNoIO() throws {
        let ioModules: Set = ["Network", "Darwin", "GameController", "Security", "CryptoKit", "IOKit", "IOUSBHost", "CoreHaptics"]
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let imports = try Set(RepoFiles.imports(of: RepoFiles.read(file)))
            XCTAssertTrue(imports.isDisjoint(with: ioModules), "\(file) imports an IO framework: \(imports.intersection(ioModules))")
        }
    }
}

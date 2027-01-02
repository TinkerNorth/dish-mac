// swift-tools-version:6.2
// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import PackageDescription

/// Every first-party target treats warnings as errors (CONTRIBUTING.md, "Zero
/// warnings"). The one exception, `LegacyFileKeychain`, is explained below.
let warningsAreErrors: [SwiftSetting] = [.treatAllWarnings(as: .error)]
/// Optional Clang coverage + MC/DC flags for `DishAtomics` during coverage builds only.
let cCoverageFlags: [String] = ProcessInfo.processInfo.environment["DISH_COVERAGE_MCDC"] == "1"
    ? [
        "-fprofile-instr-generate",
        "-fcoverage-mapping",
        "-fcoverage-mcdc",
        "-Xclang",
        "-fmcdc-max-conditions=12",
        "-Wno-error=mcdc-too-many-conditions"
    ]
    : []
/// The same rule for the one C target, in clang's words.
let cWarningsAreErrors: [CSetting] = [.unsafeFlags(["-Wall", "-Wextra", "-Werror"] + cCoverageFlags)]

let package = Package(
    name: "Dish",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    dependencies: [
        // The crash reporter behind the Share crash reports switch, pinned
        // exactly like the lint tools; it reaches the app only through
        // `DishCrashUpload`, so the engine's dependency list stays Apple-only.
        .package(url: "https://github.com/getsentry/sentry-cocoa", exact: "9.37.0")
    ],
    targets: [
        // The pure protocol core: wire codecs, crypto, protocol constants and
        // policy reducers. Foundation + CryptoKit only; the import allowlist is
        // pinned by ImportBoundariesTests.
        .target(
            name: "DishCore",
            path: "Sources/DishCore",
            resources: [
                // The controller database the app was built with, byte for
                // byte as dish-website publishes `/controllers/v1/`; copied,
                // not processed, so the digests in its manifest still hold.
                .copy("Resources/controllers-v1")
            ],
            swiftSettings: warningsAreErrors
        ),
        // The unidirectional-dataflow kernel: StateSource, Composer, Controller,
        // Repository, AsyncState. Foundation + Combine only.
        .target(
            name: "DishKernel",
            path: "Sources/DishKernel",
            swiftSettings: warningsAreErrors
        ),
        // Lock-free loads, stores and read-modify-writes for the hot paths,
        // since macOS 13 has no Swift Synchronization module. C, depending
        // on nothing.
        .target(
            name: "DishAtomics",
            path: "Sources/DishAtomics",
            cSettings: cWarningsAreErrors
        ),
        // The headless engine: sockets, REST, stores, the controller bridge,
        // the composition root. No SwiftUI or AppKit; the app hands it
        // `LifecycleSignals` and binds to what it publishes.
        .target(
            name: "DishEngine",
            dependencies: ["DishCore", "DishKernel", "DishAtomics"],
            path: "Sources/DishEngine",
            swiftSettings: warningsAreErrors
        ),
        // The Sentry SDK behind the crash-reporting switch, armed only by a
        // build that carries a DSN. Its own module, so the SDK is the one
        // third-party import in the tree and the engine never sees it.
        .target(
            name: "DishCrashUpload",
            dependencies: ["DishEngine", "DishCore", .product(name: "Sentry", package: "sentry-cocoa")],
            path: "Sources/DishCrashUpload",
            swiftSettings: warningsAreErrors
        ),
        // Generated Apple design tokens (D-76): Sendable colours (with Increase
        // Contrast per D-60), typography (including DishFont.Large per D-25),
        // spacing, radii, sizes, layout metrics and shadows.
        .target(
            name: "DishTokens",
            path: "Sources/DishTokens",
            swiftSettings: warningsAreErrors
        ),
        // The SwiftUI projection and the AppKit glue.
        .executableTarget(
            name: "Dish",
            dependencies: ["DishEngine", "DishCore", "DishKernel", "DishCrashUpload", "DishTokens"],
            path: "Sources/Dish",
            resources: [
                // SwiftPM compiles the String Catalog into per-locale
                // Localizable.strings inside the bundle. THIRD_PARTY.md is
                // the root notice's copy (VersionConsistencyTests pins it),
                // read by the Licenses page.
                .process("Resources")
            ],
            swiftSettings: warningsAreErrors
        ),
        // The frame-path bench: the production objects in their thread roles
        // against a loopback satellite, timed and counted; run by hand and by
        // the measurements workflow.
        .executableTarget(
            name: "DishBench",
            dependencies: ["DishEngine", "DishCore"],
            path: "Sources/DishBench",
            swiftSettings: warningsAreErrors
        ),
        // Test support only. Holds the one call to the deprecated SecKeychain
        // API (the only prompt-free way to mint a TLS identity for the in-process
        // satellite), compiled with warnings suppressed so that call cannot
        // spread: it is made nowhere else. See the file's header.
        .target(
            name: "LegacyFileKeychain",
            path: "Tests/Support/LegacyFileKeychain",
            swiftSettings: [.unsafeFlags(["-suppress-warnings"])]
        ),
        .testTarget(
            name: "DishEngineTests",
            dependencies: ["DishEngine", "DishAtomics", "DishKernelProbes", "DishTestSupport", "LegacyFileKeychain"],
            path: "Tests/DishEngineTests",
            // Read by path, byte for byte: a resource copy would only add a bundle.
            exclude: ["ControllerDb/Fixtures"],
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishTests",
            dependencies: ["Dish", "DishTokens", "DishEngine", "DishKernelProbes", "DishTestSupport"],
            path: "Tests/DishTests",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishCrashUploadTests",
            dependencies: ["DishCrashUpload", "DishEngine", "DishCore"],
            path: "Tests/DishCrashUploadTests",
            swiftSettings: warningsAreErrors
        ),
        // The rules of the repository, read from the tree: import boundaries,
        // the dependency graph, license headers, the version mirrors, the lint
        // thresholds, and the absence of suppressions and mutable statics.
        .testTarget(
            name: "ArchitectureTests",
            path: "Tests/ArchitectureTests",
            // Read by path, byte for byte, as DishEngineTests reads its fixtures.
            exclude: ["Fixtures"],
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishBenchTests",
            dependencies: ["DishBench", "DishCore"],
            path: "Tests/DishBenchTests",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishCoreTests",
            dependencies: ["DishCore", "DishTestSupport"],
            path: "Tests/DishCoreTests",
            exclude: ["Fixtures"],
            swiftSettings: warningsAreErrors
        ),
        // Emission probes and the repository contract every kernel user's
        // tests share. No XCTest dependency, so a regular target can hold it.
        .target(
            name: "DishKernelProbes",
            dependencies: ["DishKernel"],
            path: "Tests/Support/DishKernelProbes",
            swiftSettings: warningsAreErrors
        ),
        // What every test target needs of XCTest itself, once: a test's own settings and the one wait.
        .target(
            name: "DishTestSupport",
            dependencies: ["DishKernelProbes"],
            path: "Tests/Support/DishTestSupport",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishKernelTests",
            dependencies: ["DishKernel", "DishKernelProbes", "DishTestSupport"],
            path: "Tests/DishKernelTests",
            swiftSettings: warningsAreErrors
        )
    ],
    swiftLanguageModes: [.v6]
)

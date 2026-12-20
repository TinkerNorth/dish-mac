// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The bundled copy of `THIRD_PARTY.md`, nil when the build left it out.
func thirdPartyNotice(in bundle: Bundle) -> String? {
    guard let url = bundle.url(forResource: "THIRD_PARTY", withExtension: "md") else { return nil }
    return try? String(contentsOf: url, encoding: .utf8)
}

/// Defers reading `THIRD_PARTY.md` off cold launch until `LicensesPage` opens,
/// caching the text on first read so SwiftUI re-renders hit disk at most once.
@MainActor
final class LazyThirdPartyNotice {
    private let bundle: Bundle
    private var loaded = false
    private var cached: String?

    init(bundle: Bundle) {
        self.bundle = bundle
    }

    func read() -> String? {
        if !loaded {
            cached = thirdPartyNotice(in: bundle)
            loaded = true
        }
        return cached
    }
}

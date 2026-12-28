// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Two-page multi-protocol first-run Welcome copy (D-98, D-102).
extension L10n {

    // MARK: - Page 1

    var welcomeEyebrow: String {
        catalog.text("Welcome")
    }

    var playYourPcOnThisMac: String {
        catalog.text("Play your PC on this Mac")
    }

    var welcomeMultiProtocolBody: String {
        paragraph(
            welcomePlaySubtitle,
            catalog.text("Works with Satellite, Sunshine, Apollo, Wolf, and Punktfunk over your local network.")
        )
    }

    var openDownloadPage: String {
        catalog.text("Open download page")
    }

    // MARK: - The bar

    var skip: String {
        catalog.text("Skip")
    }

    var next: String {
        catalog.text("Next")
    }

    var finish: String {
        catalog.text("Finish")
    }
}

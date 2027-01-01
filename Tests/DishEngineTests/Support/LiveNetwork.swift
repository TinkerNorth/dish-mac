// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// For a test that speaks to the network this Mac sits on: its mDNS daemon, its router. Skipped
/// unless asked for, since on a developer's Mac that is their home network. CI asks for it.
func requireLiveNetwork() throws {
    try XCTSkipUnless(
        ProcessInfo.processInfo.environment["DISH_LIVE_NETWORK"] == "1",
        "speaks to the network this Mac is on; runs only with DISH_LIVE_NETWORK=1"
    )
}

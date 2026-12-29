// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Injects ONLY the 6 thin `@Observable` UI stores into a SwiftUI scene hierarchy.
/// `AppContainer` itself is strictly headless and non-`@Observable` (`ERR-R4-17`)
/// and is never placed into SwiftUI `.environment(...)`.
extension View {
    func dishStores(_ container: AppContainer) -> some View {
        environment(container.playSession)
            .environment(container.connections)
            .environment(container.controllers)
            .environment(container.library)
            .environment(container.settings)
            .environment(container.diagnostics)
    }
}

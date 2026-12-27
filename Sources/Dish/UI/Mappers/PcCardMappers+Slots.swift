// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

func pcSlotsLine(_ summary: ConnectionSummary, words: L10n) -> (value: String, tone: Color) {
    let capacity = max(1, summary.maxControllers)
    let yours = summary.boundSlotIds.count
    let elsewhere = max(0, summary.otherSlots)
    let total = min(capacity, yours + elsewhere)
    let tone = total >= capacity ? DishTheme.warning : (total > 0 ? DishTheme.onSurface : DishTheme.muted)
    if yours > 0, elsewhere > 0 {
        return (words.nOfNNYoursNElsewhere(total, capacity, yours, elsewhere), tone)
    }
    if elsewhere > 0 {
        return (words.nOfNNElsewhere(total, capacity, elsewhere), tone)
    }
    if yours > 0 {
        return (words.nOfNNYours(total, capacity, yours), tone)
    }
    return (words.nOfN(total, capacity), tone)
}

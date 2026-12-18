// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Foundation

/// Pure filtered view state for `DiagnosticsEventsSection` (100% V9–V12 pure).
struct DiagnosticsEventsViewState: Equatable {
    let lines: [DiagnosticsEventLine]
    let transcript: String
    let canCopy: Bool
    let emptySearchNote: String?
}

func diagnosticsEventsViewState(
    _ events: [DiagnosticsEvent],
    query: String,
    locale: Locale = .current,
    timeZone: TimeZone = .current,
    words: L10n = .app
) -> DiagnosticsEventsViewState {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let lines = diagnosticsEventLines(events, query: trimmed, locale: locale, timeZone: timeZone, words: words)
    let matchingIds = Set(lines.map(\.id))
    let matchingEvents = trimmed.isEmpty ? events : events.filter { matchingIds.contains($0.id) }
    let emptySearchNote = !trimmed.isEmpty && lines.isEmpty ? words.noMatchingEventsMessage : nil
    return DiagnosticsEventsViewState(
        lines: lines,
        transcript: eventsTranscript(matchingEvents, locale: locale, timeZone: timeZone, words: words),
        canCopy: !matchingEvents.isEmpty,
        emptySearchNote: emptySearchNote
    )
}

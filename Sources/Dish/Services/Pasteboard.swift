// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import SwiftUI

/// The clipboard as a value the scene hands its pages, so a Copy button
/// calls an action instead of reaching for `NSPasteboard` itself. Outside
/// the scene (a test, a preview) it copies nothing.
struct Pasteboard {
    let copy: @Sendable (String) -> Void

    static let system = Pasteboard { copyToGeneralPasteboard($0) }
    static let inert = Pasteboard { ignoreCopy($0) }

    /// Attempts native first-responder Copy first (for text fields and selectable
    /// text). When no text responder handles `copy:`, copies `fallback` (such as
    /// a focused card's address or name) and returns `true`.
    @MainActor
    static func copySelectedOrFallback(_ fallback: String?) -> Bool {
        if NSApplication.shared.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) {
            return false
        }
        guard let fallback, !fallback.isEmpty else { return false }
        copyToGeneralPasteboard(fallback)
        return true
    }

    @MainActor
    static func sendEditAction(_ selector: Selector) {
        NSApplication.shared.sendAction(selector, to: nil, from: nil)
    }
}

private func copyToGeneralPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

private func ignoreCopy(_: String) {}

extension EnvironmentValues {
    @Entry var pasteboard = Pasteboard.inert
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Observation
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
        if canPerformEditAction(#selector(NSText.copy(_:))),
           NSApplication.shared.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        {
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

    /// Queries the live AppKit responder chain and `NSUserInterfaceValidations` /
    /// `NSMenuItemValidation` so Edit menu items reflect real text-responder state.
    @MainActor
    static func canPerformEditAction(_ selector: Selector) -> Bool {
        let probe = NSMenuItem(title: "", action: selector, keyEquivalent: "")
        guard let target = NSApplication.shared.target(forAction: selector, to: nil, from: probe) as AnyObject? else {
            return false
        }
        if let menuValidator = target as? any NSMenuItemValidation {
            return menuValidator.validateMenuItem(probe)
        }
        if let uiValidator = target as? any NSUserInterfaceValidations {
            return uiValidator.validateUserInterfaceItem(probe)
        }
        return true
    }
}

/// Snapshot of which native AppKit Edit actions the current first responder supports.
struct EditMenuCapabilities: Equatable, Sendable {
    var canCut = false
    var canCopy = false
    var canPaste = false
    var canDelete = false
    var canSelectAll = false
}

/// Tracks AppKit first-responder Edit menu availability via focus, selection,
/// and menu-tracking notifications without polling.
@MainActor
@Observable
final class EditMenuState {
    private(set) var capabilities = EditMenuCapabilities()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let probe: @MainActor () -> EditMenuCapabilities

    init(probe: (@MainActor () -> EditMenuCapabilities)? = nil) {
        self.probe = probe ?? {
            EditMenuCapabilities(
                canCut: Pasteboard.canPerformEditAction(#selector(NSText.cut(_:))),
                canCopy: Pasteboard.canPerformEditAction(#selector(NSText.copy(_:))),
                canPaste: Pasteboard.canPerformEditAction(#selector(NSText.paste(_:))),
                canDelete: Pasteboard.canPerformEditAction(#selector(NSText.delete(_:))),
                canSelectAll: Pasteboard.canPerformEditAction(#selector(NSResponder.selectAll(_:)))
            )
        }
    }

    func install() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSTextView.didChangeSelectionNotification,
            NSWindow.didBecomeKeyNotification,
            NSMenu.didBeginTrackingNotification
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    func refresh() {
        let next = probe()
        guard next != capabilities else { return }
        capabilities = next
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

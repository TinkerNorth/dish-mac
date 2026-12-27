// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Foundation

/// Idempotent `NotificationCenter` observer for macOS screen-parameter & display-profile
/// changes (D-103): safe across repeated main-window close/reopen `.onAppear` calls.
@MainActor
final class DisplayMetricsMonitor {
    private var token: (any NSObjectProtocol)?
    private var center: NotificationCenter?
    private var onChange: (@MainActor () -> Void)?

    var isObserving: Bool {
        token != nil
    }

    func install(
        center: NotificationCenter = .default,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.onChange = onChange
        onChange()
        if let token, self.center !== center {
            self.center?.removeObserver(token)
            self.token = nil
        }
        guard token == nil else { return }
        self.center = center
        token = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onChange?()
            }
        }
    }

    func stop() {
        if let token {
            center?.removeObserver(token)
            self.token = nil
        }
        center = nil
        onChange = nil
    }
}

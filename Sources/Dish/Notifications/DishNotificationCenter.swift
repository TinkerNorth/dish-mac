// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Observation

/// The queue of banners the `NotificationOverlay` renders, newest last.
/// Two posts with the same non-nil `key` replace each other; a banner with a
/// positive duration dismisses itself; the queue never holds more than
/// `maxVisible`, evicting the oldest.
@MainActor
@Observable
final class DishNotificationCenter {

    private(set) var visible: [DishNotification] = []

    var state: [DishNotification] {
        visible
    }

    @ObservationIgnored private let ticker: any MainActorTicker
    @ObservationIgnored private var nextId: Int64 = 1
    @ObservationIgnored private var pendingDismissals: [Int64: any TickerHandle] = [:]
    private nonisolated static let maxVisible = 6

    init(ticker: any MainActorTicker) {
        self.ticker = ticker
    }

    // MARK: - Publish

    /// Returns the id so the caller can dismiss early.
    @discardableResult
    func add(
        severity: DishNotification.Severity = .info,
        title: String,
        body: String? = nil,
        glyph: String? = nil,
        action: DishNotification.Action? = nil,
        key: String? = nil,
        dismissible: Bool = true,
        durationMs: Int? = nil
    ) -> Int64 {
        replacePriorPost(withKey: key)
        let id = nextId
        nextId &+= 1
        let resolvedDuration = durationMs ?? Self.defaultDuration(for: severity)
        let notification = DishNotification(
            id: id,
            severity: severity,
            title: title,
            body: body,
            glyph: glyph ?? Self.defaultGlyph(for: severity),
            action: action,
            key: key,
            dismissible: dismissible,
            durationMs: resolvedDuration
        )
        setVisible(Array((visible + [notification]).suffix(Self.maxVisible)))
        cancelDismissalsOfEvicted()
        if resolvedDuration > 0 {
            scheduleAutoDismiss(id: id, after: resolvedDuration)
        }
        return id
    }

    @discardableResult
    func error(title: String, body: String? = nil, action: DishNotification.Action? = nil, key: String? = nil) -> Int64 {
        add(severity: .error, title: title, body: body, action: action, key: key)
    }

    @discardableResult
    func warn(title: String, body: String? = nil, action: DishNotification.Action? = nil, key: String? = nil) -> Int64 {
        add(severity: .warn, title: title, body: body, action: action, key: key)
    }

    @discardableResult
    func info(title: String, body: String? = nil, action: DishNotification.Action? = nil, key: String? = nil) -> Int64 {
        add(severity: .info, title: title, body: body, action: action, key: key)
    }

    @discardableResult
    func success(title: String, body: String? = nil, action: DishNotification.Action? = nil, key: String? = nil) -> Int64 {
        add(severity: .success, title: title, body: body, action: action, key: key)
    }

    // MARK: - Dismiss

    func dismiss(id: Int64) {
        cancelDismissal(id: id)
        setVisible(visible.filter { $0.id != id })
    }

    func dismissAll() {
        for id in pendingDismissals.keys {
            cancelDismissal(id: id)
        }
        setVisible([])
    }

    // MARK: - Internals

    private func setVisible(_ next: [DishNotification]) {
        guard next != visible else { return }
        visible = next
    }

    private func replacePriorPost(withKey key: String?) {
        guard let key, !key.isEmpty, let priorId = visible.first(where: { $0.key == key })?.id else { return }
        cancelDismissal(id: priorId)
        setVisible(visible.filter { $0.key != key })
    }

    /// An eviction drops the oldest banner from the queue; its timer goes too.
    private func cancelDismissalsOfEvicted() {
        let live = Set(visible.map(\.id))
        for id in pendingDismissals.keys where !live.contains(id) {
            cancelDismissal(id: id)
        }
    }

    /// Info and success auto-dismiss quickly; warnings and errors linger.
    private static func defaultDuration(for severity: DishNotification.Severity) -> Int {
        switch severity {
        case .info, .success: DishNotification.durationShort
        case .warn, .error: DishNotification.durationLong
        }
    }

    private static func defaultGlyph(for severity: DishNotification.Severity) -> String {
        switch severity {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func scheduleAutoDismiss(id: Int64, after durationMs: Int) {
        pendingDismissals[id] = ticker.scheduleOnce(after: Double(durationMs) / 1000.0) { [weak self] in
            self?.dismiss(id: id)
        }
    }

    private func cancelDismissal(id: Int64) {
        pendingDismissals.removeValue(forKey: id)?.cancel()
    }
}

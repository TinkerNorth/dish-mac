// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishEngine
import Foundation
import UserNotifications

/// The IO edge that tells the user, once, that a closed window did not quit
/// Dish. The decision to say it is `shouldAnnounceBackground` in the core;
/// this is only the saying.
@MainActor
protocol BackgroundAnnouncing: AnyObject {
    func announce()
}

/// Stable category and action identifiers for interactive macOS notifications.
enum SystemNotificationID {
    static let backgroundCategory = "dish.background"
    static let connectionTroubleCategory = "dish.connection_trouble"
    static let streamingActiveCategory = "dish.streaming_active"
    static let updateAvailableCategory = "dish.update_available"

    static let showAction = "dish.action.show"
    static let reconnectAction = "dish.action.reconnect"
    static let stopStreamingAction = "dish.action.stop_streaming"
    static let showSettingsAction = "dish.action.show_settings"

    static let connectionIdKey = "dish.connection_id"
}

/// Pure route produced from a macOS notification banner click or action button.
enum SystemNotificationRoute: Equatable, Sendable {
    case showHome
    case showPc(connectionId: String)
    case reconnectPc(connectionId: String)
    case stopStreaming
    case showSettings
}

/// Pure routing function for notification responses (unit-tested directly).
func routeSystemNotificationAction(
    categoryId: String,
    actionId: String,
    connectionId: String?
) -> SystemNotificationRoute? {
    if actionId == UNNotificationDismissActionIdentifier {
        return nil
    }
    switch actionId {
    case SystemNotificationID.showAction:
        return .showHome
    case SystemNotificationID.reconnectAction:
        return connectionId.map { .reconnectPc(connectionId: $0) } ?? .showHome
    case SystemNotificationID.stopStreamingAction:
        return .stopStreaming
    case SystemNotificationID.showSettingsAction:
        return .showSettings
    case UNNotificationDefaultActionIdentifier:
        return defaultRoute(forCategory: categoryId, connectionId: connectionId)
    default:
        return nil
    }
}

private func defaultRoute(forCategory categoryId: String, connectionId: String?) -> SystemNotificationRoute? {
    switch categoryId {
    case SystemNotificationID.backgroundCategory, SystemNotificationID.streamingActiveCategory:
        .showHome
    case SystemNotificationID.connectionTroubleCategory:
        connectionId.map { .showPc(connectionId: $0) } ?? .showHome
    case SystemNotificationID.updateAvailableCategory:
        .showSettings
    default:
        nil
    }
}

/// Pure background alert transition tracker: emits trouble notifications only
/// when the window is hidden and a live session newly enters trouble, and
/// emits update notifications once per available version while hidden.
struct BackgroundAlertTracker: Equatable, Sendable {
    struct Emission: Equatable, Sendable {
        let troubledPcs: [(id: String, name: String)]
        let recoveredIds: [String]
        let availableUpdateVersion: String?

        static func == (lhs: Emission, rhs: Emission) -> Bool {
            lhs.troubledPcs.map(\.id) == rhs.troubledPcs.map(\.id)
                && lhs.troubledPcs.map(\.name) == rhs.troubledPcs.map(\.name)
                && lhs.recoveredIds == rhs.recoveredIds
                && lhs.availableUpdateVersion == rhs.availableUpdateVersion
        }
    }

    private var alertedTroubleIds: Set<String> = []
    private var alertedUpdateVersion: String?

    mutating func evaluate(_ snapshot: LiveHealthSnapshot) -> Emission {
        let boundIds = Set(snapshot.slots.compactMap(\.boundConnectionId))
        let troubled = snapshot.connections.filter { conn in
            switch conn.live {
            case .unstable: true
            case .connecting: boundIds.contains(conn.id) || !conn.boundSlotIds.isEmpty
            case .connected, .found, .stale, .saved, .ready: false
            }
        }
        let troubledIds = Set(troubled.map(\.id))
        let recovered = alertedTroubleIds.subtracting(troubledIds).sorted()
        alertedTroubleIds.subtract(recovered)

        guard !snapshot.windowVisible else {
            return Emission(troubledPcs: [], recoveredIds: recovered, availableUpdateVersion: nil)
        }

        let newlyTroubled = troubled
            .filter { !alertedTroubleIds.contains($0.id) }
            .map { (id: $0.id, name: connectionTitle($0)) }
        alertedTroubleIds.formUnion(newlyTroubled.map(\.id))

        var updateVersion: String?
        if snapshot.update.phase == .available,
           !snapshot.update.availableVersion.isEmpty,
           snapshot.update.availableVersion != alertedUpdateVersion
        {
            updateVersion = snapshot.update.availableVersion
            alertedUpdateVersion = snapshot.update.availableVersion
        }

        return Emission(
            troubledPcs: newlyTroubled,
            recoveredIds: recovered,
            availableUpdateVersion: updateVersion
        )
    }
}

/// Interactive macOS `UNUserNotificationCenter` service and delegate.
/// Guarded strictly on `.app` bundles (skipping `launch-smoke`), with zero
/// `@unchecked Sendable` (extracts Sendable strings synchronously on callback
/// before hopping to `@MainActor`).
@MainActor
final class SystemNotificationService: NSObject, BackgroundAnnouncing {
    struct Handlers {
        let showHome: @MainActor () -> Void
        let showPc: @MainActor (String) -> Void
        let reconnectPc: @MainActor (String) -> Void
        let stopStreaming: @MainActor () -> Void
        let showSettings: @MainActor () -> Void
    }

    private let words = L10n.app
    private let isEnabledBundle: Bool
    private var handlers: Handlers?
    private var tracker = BackgroundAlertTracker()
    private var cancellable: AnyCancellable?
    private var installed = false

    init(bundle: Bundle = .main) {
        isEnabledBundle = bundle.bundleURL.pathExtension == "app"
            && bundle.bundleIdentifier != "com.tinkernorth.dish.mac.launch-smoke"
        super.init()
    }

    func bind(health: AnyPublisher<LiveHealthSnapshot, Never>, handlers: Handlers) {
        self.handlers = handlers
        installCenterIfNeeded()
        cancellable = health.sink { [weak self] snapshot in
            self?.handleHealth(snapshot)
        }
    }

    func announce() {
        guard isEnabledBundle else { return }
        installCenterIfNeeded()
        post(
            identifier: SystemNotificationID.backgroundCategory,
            categoryId: SystemNotificationID.backgroundCategory,
            title: words.stillRunningTitle,
            body: words.stillRunningBody
        )
    }

    func postStreamingActive(title: String, body: String) {
        guard isEnabledBundle else { return }
        installCenterIfNeeded()
        post(
            identifier: SystemNotificationID.streamingActiveCategory,
            categoryId: SystemNotificationID.streamingActiveCategory,
            title: title,
            body: body
        )
    }

    private func handleHealth(_ snapshot: LiveHealthSnapshot) {
        let emission = tracker.evaluate(snapshot)
        guard isEnabledBundle else { return }
        if !emission.recoveredIds.isEmpty {
            let ids = emission.recoveredIds.map { "\(SystemNotificationID.connectionTroubleCategory).\($0)" }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
        for pc in emission.troubledPcs {
            post(
                identifier: "\(SystemNotificationID.connectionTroubleCategory).\(pc.id)",
                categoryId: SystemNotificationID.connectionTroubleCategory,
                title: words.connectionTroubleTitle(pc.name),
                body: words.connectionTroubleBody,
                userInfo: [SystemNotificationID.connectionIdKey: pc.id]
            )
        }
        if let version = emission.availableUpdateVersion {
            post(
                identifier: "\(SystemNotificationID.updateAvailableCategory).\(version)",
                categoryId: SystemNotificationID.updateAvailableCategory,
                title: words.updateAvailableNotificationTitle(version),
                body: words.updateAvailableNotificationBody
            )
        }
    }

    private func installCenterIfNeeded() {
        guard isEnabledBundle, !installed else { return }
        installed = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(makeCategories())
    }

    private func makeCategories() -> Set<UNNotificationCategory> {
        let showAction = UNNotificationAction(
            identifier: SystemNotificationID.showAction,
            title: words.showDish,
            options: [.foreground]
        )
        let reconnectAction = UNNotificationAction(
            identifier: SystemNotificationID.reconnectAction,
            title: words.reconnectMenu,
            options: []
        )
        let stopAction = UNNotificationAction(
            identifier: SystemNotificationID.stopStreamingAction,
            title: words.stopStreaming,
            options: [.destructive]
        )
        let showSettingsAction = UNNotificationAction(
            identifier: SystemNotificationID.showSettingsAction,
            title: words.showSettings,
            options: [.foreground]
        )
        return [
            UNNotificationCategory(
                identifier: SystemNotificationID.backgroundCategory,
                actions: [showAction],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: SystemNotificationID.connectionTroubleCategory,
                actions: [reconnectAction, showAction],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: SystemNotificationID.streamingActiveCategory,
                actions: [showAction, stopAction],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: SystemNotificationID.updateAvailableCategory,
                actions: [showSettingsAction],
                intentIdentifiers: []
            )
        ]
    }

    private func post(
        identifier: String,
        categoryId: String,
        title: String,
        body: String,
        userInfo: [String: String] = [:]
    ) {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            guard await (try? center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = categoryId
            content.userInfo = userInfo
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    fileprivate func dispatchRoute(categoryId: String, actionId: String, connectionId: String?) {
        guard let route = routeSystemNotificationAction(
            categoryId: categoryId,
            actionId: actionId,
            connectionId: connectionId
        ) else { return }
        switch route {
        case .showHome: handlers?.showHome()
        case let .showPc(id): handlers?.showPc(id)
        case let .reconnectPc(id): handlers?.reconnectPc(id)
        case .stopStreaming: handlers?.stopStreaming()
        case .showSettings: handlers?.showSettings()
        }
    }
}

extension SystemNotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let categoryId = content.categoryIdentifier
        let actionId = response.actionIdentifier
        let connectionId = content.userInfo[SystemNotificationID.connectionIdKey] as? String
        Task { @MainActor [weak self] in
            self?.dispatchRoute(categoryId: categoryId, actionId: actionId, connectionId: connectionId)
        }
        completionHandler()
    }
}

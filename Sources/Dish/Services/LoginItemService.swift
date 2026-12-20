// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Foundation
import ServiceManagement
import SwiftUI

/// Production `SMAppService.mainApp` gateway for Launch at Login (D-72 §4).
/// Strictly guarded on a real `.app` bundle (and skips `launch-smoke`) so tests,
/// bare `swift run` binaries, and CI smoke launches never mutate Login Items.
@MainActor
final class SMAppServiceLoginItemGateway: LoginItemGateway {

    private let isBundledApp: Bool

    init(bundle: Bundle = .main) {
        isBundledApp = bundle.bundleURL.pathExtension == "app"
            && bundle.bundleIdentifier != "com.tinkernorth.dish.mac.launch-smoke"
    }

    var status: LoginItemStatus {
        guard isBundledApp else { return .notRegistered }
        return mapStatus(SMAppService.mainApp.status)
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> LoginItemStatus {
        guard isBundledApp else { return .notRegistered }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            return mapStatus(SMAppService.mainApp.status)
        }
        return mapStatus(SMAppService.mainApp.status)
    }

    private func mapStatus(_ raw: SMAppService.Status) -> LoginItemStatus {
        switch raw {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }
}

/// Environment seam opening System Settings › General › Login Items.
struct OpenLoginItemsAction {
    let open: @MainActor () -> Void

    static let system = OpenLoginItemsAction {
        SMAppService.openSystemSettingsLoginItems()
    }

    static let inert = OpenLoginItemsAction {}
}

extension EnvironmentValues {
    @Entry var openLoginItems = OpenLoginItemsAction.inert
}

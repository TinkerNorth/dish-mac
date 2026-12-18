// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Status of Dish's login item registration without exposing `ServiceManagement`
/// into `DishEngine` (ImportBoundariesTests).
package enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

/// Engine-side seam for Launch at Login (`SMAppService.mainApp` lives in `Dish`).
@MainActor
package protocol LoginItemGateway: AnyObject {
    var status: LoginItemStatus { get }
    @discardableResult
    func setEnabled(_ enabled: Bool) -> LoginItemStatus
}

/// Safe no-op default for tests, bare binaries, and smoke launches.
@MainActor
package final class NoopLoginItemGateway: LoginItemGateway {
    package private(set) var status: LoginItemStatus

    package init(status: LoginItemStatus = .notRegistered) {
        self.status = status
    }

    @discardableResult
    package func setEnabled(_ enabled: Bool) -> LoginItemStatus {
        status = enabled ? .enabled : .notRegistered
        return status
    }
}

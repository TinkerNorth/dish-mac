// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import Foundation

/// Shortcuts & Spotlight entity representing a paired Satellite or Moonlight PC.
struct PairedPcEntity: AppEntity, Identifiable, Hashable, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Paired PC", table: "AppIntents")
    )

    static let defaultQuery = PairedPcEntityQuery()

    let id: String
    let name: String
    let address: String
    let isMoonlight: Bool

    var displayRepresentation: DisplayRepresentation {
        let icon = isMoonlight ? "desktopcomputer" : "antenna.radiowaves.left.and.right"
        return DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(address)",
            image: .init(systemName: icon)
        )
    }
}

/// Entity query reading live paired PCs through `@Dependency` (`DishIntentContext`).
struct PairedPcEntityQuery: EntityQuery {
    @Dependency private var context: DishIntentContext

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PairedPcEntity] {
        let wanted = Set(identifiers)
        return context.pairedPcs().filter { wanted.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PairedPcEntity] {
        context.pairedPcs()
    }

    @MainActor
    func defaultResult() async -> PairedPcEntity? {
        context.pairedPcs().first
    }
}

/// Target destinations exposed to Shortcuts & Spotlight by `OpenDishPlaceIntent`.
enum DishPlaceEntity: String, AppEnum, Sendable {
    case home
    case controllers
    case connections
    case settings
    case diagnostics

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Dish Place", table: "AppIntents")
    )

    static let caseDisplayRepresentations: [DishPlaceEntity: DisplayRepresentation] = [
        .home: DisplayRepresentation(title: LocalizedStringResource("Home", table: "AppIntents")),
        .controllers: DisplayRepresentation(title: LocalizedStringResource("Controllers", table: "AppIntents")),
        .connections: DisplayRepresentation(title: LocalizedStringResource("Connections", table: "AppIntents")),
        .settings: DisplayRepresentation(title: LocalizedStringResource("Settings", table: "AppIntents")),
        .diagnostics: DisplayRepresentation(title: LocalizedStringResource("Diagnostics", table: "AppIntents"))
    ]

    var externalRequest: ExternalRequest {
        switch self {
        case .home: .showDestination(.home)
        case .controllers: .showDestination(.controllers)
        case .connections: .showDestination(.connections)
        case .settings: .showDestination(.settings)
        case .diagnostics: .showPage(.diagnostics)
        }
    }

    func localizedTitle(words: L10n = .app) -> String {
        switch self {
        case .home: words.home
        case .controllers: words.controllers
        case .connections: words.connections
        case .settings: words.settings
        case .diagnostics: words.diagnostics
        }
    }
}

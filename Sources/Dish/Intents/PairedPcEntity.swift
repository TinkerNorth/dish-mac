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

/// Entity query reading live paired PCs through `@Dependency` (`DishIntentContext`),
/// conforming to `EntityStringQuery` so users can search PCs by name or address in Shortcuts/Spotlight.
struct PairedPcEntityQuery: EntityStringQuery {
    @Dependency private var context: DishIntentContext

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PairedPcEntity] {
        let wanted = Set(identifiers)
        return context.pairedPcs().filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PairedPcEntity] {
        filterPairedPcEntities(context.pairedPcs(), query: string)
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

func filterPairedPcEntities(_ entities: [PairedPcEntity], query: String) -> [PairedPcEntity] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return entities }
    return entities.filter { pc in
        pc.name.localizedCaseInsensitiveContains(trimmed)
            || pc.address.localizedCaseInsensitiveContains(trimmed)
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

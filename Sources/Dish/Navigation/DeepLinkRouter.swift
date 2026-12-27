// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Safe, read-only or prefill-only actions decoded from a `dish://` URL (N-12).
/// Strict zero-auto-mutation law: deep links never auto-pair, auto-connect,
/// unbind, forget, or change settings without explicit user confirmation.
enum DeepLinkAction: Equatable, Sendable {
    case navigate(ExternalRequest)
    case scan
    case customConnection(proto: CustomConnectionProtocol, prefillAddress: String, prefillUdpPort: String)
}

/// Pure `dish://` URL router (D-86.1, D-88, N-12):
/// - `dish://home` (or `dish://`)
/// - `dish://binding/<id>` (and `dish://bindings/<id>`)
/// - `dish://controllers` and `dish://controllers/<id>` (plus `dish://controller/<id>`)
/// - `dish://connections` and `dish://connections/<id>` (plus `dish://pc/<id>`)
/// - `dish://settings`
/// - `dish://diagnostics`
/// - `dish://setup` (optional `?slot=<id>`)
/// - `dish://scan`
/// - `dish://custom-connection` (prefill-only: `?host=...&protocol=satellite|moonlight&port=...`, also accepts `address=`)
func routeDeepLink(_ url: URL) -> DeepLinkAction? {
    guard url.scheme?.lowercased() == "dish",
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else
    {
        return nil
    }
    let route = (components.host ?? "").lowercased()
    let pathParts = components.path
        .split(separator: "/", omittingEmptySubsequences: true)
        .map(String.init)
    let query = queryDictionary(from: components.queryItems)
    return routeHost(route, pathParts: pathParts, query: query)
}

private func routeHost(_ route: String, pathParts: [String], query: [String: String]) -> DeepLinkAction? {
    switch route {
    case "", "home":
        return pathParts.isEmpty ? .navigate(.showDestination(.home)) : nil
    case "bindings":
        return routeCollectionOrDetail(pathParts: pathParts, root: .home) { .editBinding(slotId: $0, preselectedConnectionId: nil) }
    case "binding":
        return routeSingleDetail(pathParts: pathParts) { .editBinding(slotId: $0, preselectedConnectionId: nil) }
    case "controllers":
        return routeCollectionOrDetail(pathParts: pathParts, root: .controllers) { .controller(slotId: $0) }
    case "controller":
        return routeSingleDetail(pathParts: pathParts) { .controller(slotId: $0) }
    case "connections":
        return routeCollectionOrDetail(pathParts: pathParts, root: .connections) { .pcDetail(connectionId: $0) }
    case "pc":
        return routeSingleDetail(pathParts: pathParts) { .pcDetail(connectionId: $0) }
    case "settings":
        return pathParts.isEmpty ? .navigate(.showDestination(.settings)) : nil
    case "diagnostics":
        return pathParts.isEmpty ? .navigate(.showPage(.diagnostics)) : nil
    case "setup":
        guard pathParts.isEmpty else { return nil }
        let seed = query["slot"].flatMap { $0.isEmpty ? nil : $0 }
        return .navigate(.showPage(.setup(seedSlotId: seed)))
    case "scan":
        return pathParts.isEmpty ? .scan : nil
    case "custom-connection":
        return routeCustomConnection(pathParts: pathParts, query: query)
    default:
        return nil
    }
}

private func routeCollectionOrDetail(
    pathParts: [String],
    root: Destination,
    detail: (String) -> Page
) -> DeepLinkAction? {
    if pathParts.isEmpty {
        return .navigate(.showDestination(root))
    }
    return routeSingleDetail(pathParts: pathParts, detail: detail)
}

private func routeSingleDetail(pathParts: [String], detail: (String) -> Page) -> DeepLinkAction? {
    guard pathParts.count == 1, !pathParts[0].isEmpty else { return nil }
    return .navigate(.showPage(detail(pathParts[0])))
}

private func routeCustomConnection(pathParts: [String], query: [String: String]) -> DeepLinkAction? {
    guard pathParts.isEmpty else { return nil }
    let proto: CustomConnectionProtocol = switch query["protocol"]?.lowercased() {
    case "moonlight": .moonlight
    case "punktfunk": .punktfunk
    case "satellite": .satellite
    case "auto": .auto
    default: .satellite
    }
    let address = (query["host"] ?? query["address"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let udpPort = (query["port"] ?? query["udpport"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return .customConnection(proto: proto, prefillAddress: address, prefillUdpPort: udpPort)
}

/// Calm toast notice reason when a `dish://` detail URL targets an unknown ID (D-86.1 Guarantee #5).
enum DeepLinkFallbackNotice: Equatable, Sendable {
    case controllerNotFound
    case pcNotFound
}

/// Resolved external request plus optional calm fallback notice for unknown IDs.
struct ResolvedDeepLink: Equatable, Sendable {
    let request: ExternalRequest
    let notice: DeepLinkFallbackNotice?
}

/// Returns the controller slot ID that should hydrate on cold launch before
/// deciding whether the deep link targets an unknown controller.
func deepLinkTargetSlotId(_ request: ExternalRequest) -> String? {
    switch request {
    case let .showPage(.controller(slotId)): slotId
    case let .showPage(.editBinding(slotId, _)): slotId
    case let .showPage(.setup(seedSlotId: .some(slotId))): slotId
    default: nil
    }
}

/// D-86.1 unknown-ID calm fallback: if a deep link targets a controller slot
/// or PC connection that is not currently known, calmly open its parent list
/// destination (or unseeded Setup) and emit a structured notice reason.
func resolveDeepLinkRequest(
    _ request: ExternalRequest,
    knownSlotIds: Set<String>,
    knownConnectionIds: Set<String>
) -> ResolvedDeepLink {
    switch request {
    case let .showPage(.controller(slotId)):
        if knownSlotIds.contains(slotId) {
            return ResolvedDeepLink(request: request, notice: nil)
        }
        return ResolvedDeepLink(request: .showDestination(.controllers), notice: .controllerNotFound)
    case let .showPage(.editBinding(slotId, _)):
        if knownSlotIds.contains(slotId) {
            return ResolvedDeepLink(request: request, notice: nil)
        }
        return ResolvedDeepLink(request: .showDestination(.home), notice: .controllerNotFound)
    case let .showPage(.pcDetail(connectionId, _)):
        if knownConnectionIds.contains(connectionId) {
            return ResolvedDeepLink(request: request, notice: nil)
        }
        return ResolvedDeepLink(request: .showDestination(.connections), notice: .pcNotFound)
    case let .showPage(.setup(seedSlotId: .some(slotId))):
        if knownSlotIds.contains(slotId) {
            return ResolvedDeepLink(request: request, notice: nil)
        }
        return ResolvedDeepLink(request: .showPage(.setup(seedSlotId: nil)), notice: .controllerNotFound)
    default:
        return ResolvedDeepLink(request: request, notice: nil)
    }
}

private func queryDictionary(from items: [URLQueryItem]?) -> [String: String] {
    guard let items else { return [:] }
    var result: [String: String] = [:]
    for item in items {
        if let value = item.value {
            result[item.name.lowercased()] = value
        }
    }
    return result
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import Foundation

/// Reports connected PCs and live controller streaming status to Shortcuts & Siri.
struct GetDishStatusIntent: AppIntent {
    static let title = LocalizedStringResource("Get Dish Status", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Check connected PCs and live controller streaming status.", table: "AppIntents")
    )
    static let openAppWhenRun = false

    @Dependency private var context: DishIntentContext

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let status = context.statusSummary()
        return .result(value: status, dialog: IntentDialog(stringLiteral: status))
    }
}

/// Disconnects every active streaming session in Dish.
struct StopStreamingIntent: AppIntent {
    static let title = LocalizedStringResource("Stop Streaming", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Disconnect all active controller streaming sessions in Dish.", table: "AppIntents")
    )
    static let openAppWhenRun = false

    @Dependency private var context: DishIntentContext

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = context.stopStreaming()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Connects or reconnects a paired PC by entity selection.
struct ConnectPcIntent: AppIntent {
    static let title = LocalizedStringResource("Connect to PC", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Connect or reconnect to a paired PC in Dish.", table: "AppIntents")
    )
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("PC", table: "AppIntents"))
    var pc: PairedPcEntity

    @Dependency private var context: DishIntentContext

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = context.connectPc(id: pc.id, fallbackName: pc.name)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Mutes or unmutes armed controller microphones in Dish.
struct ToggleControllerMicIntent: AppIntent {
    static let title = LocalizedStringResource("Toggle Controller Microphone", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Mute or unmute armed controller microphones in Dish.", table: "AppIntents")
    )
    static let openAppWhenRun = false

    @Dependency private var context: DishIntentContext

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = context.toggleMic()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Opens Dish to a chosen root section or Diagnostics.
struct OpenDishPlaceIntent: AppIntent {
    static let title = LocalizedStringResource("Open Dish Place", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Open a specific section in Dish.", table: "AppIntents")
    )
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Place", table: "AppIntents"), default: .home)
    var place: DishPlaceEntity

    @Dependency private var context: DishIntentContext

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = context.openPlace(place)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Exposes Dish's primary actions to Spotlight and the Shortcuts app.
struct DishShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetDishStatusIntent(),
            phrases: [
                "Check status in \(.applicationName)",
                "Get \(.applicationName) status"
            ],
            shortTitle: LocalizedStringResource("Check Dish Status", table: "AppIntents"),
            systemImageName: "gamecontroller"
        )
        AppShortcut(
            intent: StopStreamingIntent(),
            phrases: [
                "Stop streaming in \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("Stop Dish Streaming", table: "AppIntents"),
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: ConnectPcIntent(),
            phrases: [
                "Connect to a PC in \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("Connect Dish to PC", table: "AppIntents"),
            systemImageName: "desktopcomputer"
        )
        AppShortcut(
            intent: ToggleControllerMicIntent(),
            phrases: [
                "Toggle microphone in \(.applicationName)",
                "Mute controller mic in \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("Toggle Dish Mic", table: "AppIntents"),
            systemImageName: "mic.slash"
        )
        AppShortcut(
            intent: OpenDishPlaceIntent(),
            phrases: [
                "Open \(\.$place) in \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("Open Dish", table: "AppIntents"),
            systemImageName: "rectangle.grid.2x2"
        )
    }
}

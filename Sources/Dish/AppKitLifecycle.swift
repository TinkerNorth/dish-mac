// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import Combine
import DishEngine
import Foundation

/// Builds the engine's lifecycle signals from AppKit's workspace and
/// application notifications. The centers are parameters so the mapping is
/// testable without a running app.
func appKitLifecycleSignals(
    workspace: NotificationCenter,
    application: NotificationCenter = .default,
    hasVisibleMainWindow: @escaping @MainActor () -> Bool = defaultHasVisibleMainWindow
) -> LifecycleSignals {
    LifecycleSignals(
        willSleep: voidPublisher(workspace, NSWorkspace.willSleepNotification),
        didWake: voidPublisher(workspace, NSWorkspace.didWakeNotification),
        willTerminate: voidPublisher(application, NSApplication.willTerminateNotification),
        didHide: voidPublisher(application, NSApplication.didHideNotification),
        didUnhide: voidPublisher(application, NSApplication.didUnhideNotification),
        didBecomeActive: voidPublisher(application, NSApplication.didBecomeActiveNotification),
        didResignActive: voidPublisher(application, NSApplication.didResignActiveNotification),
        didMiniaturize: miniaturizePublisher(application, hasVisibleMainWindow: hasVisibleMainWindow),
        didDeminiaturize: deminiaturizePublisher(application),
        screensDidSleep: voidPublisher(workspace, NSWorkspace.screensDidSleepNotification),
        screensDidWake: voidPublisher(workspace, NSWorkspace.screensDidWakeNotification)
    )
}

private func voidPublisher(_ center: NotificationCenter, _ name: Notification.Name) -> AnyPublisher<Void, Never> {
    center.publisher(for: name)
        .map(discardNotification)
        .eraseToAnyPublisher()
}

private func miniaturizePublisher(
    _ center: NotificationCenter,
    hasVisibleMainWindow: @escaping @MainActor () -> Bool
) -> AnyPublisher<Void, Never> {
    center.publisher(for: NSWindow.didMiniaturizeNotification)
        .filter { notification in
            let window = notification.object as? NSWindow
            return MainActor.assumeIsolated {
                if let window, !isMainAppWindow(window) {
                    return false
                }
                return !hasVisibleMainWindow()
            }
        }
        .map(discardNotification)
        .eraseToAnyPublisher()
}

private func deminiaturizePublisher(_ center: NotificationCenter) -> AnyPublisher<Void, Never> {
    center.publisher(for: NSWindow.didDeminiaturizeNotification)
        .filter { notification in
            let window = notification.object as? NSWindow
            return MainActor.assumeIsolated {
                guard let window else { return true }
                return isMainAppWindow(window)
            }
        }
        .map(discardNotification)
        .eraseToAnyPublisher()
}

@MainActor
private func isMainAppWindow(_ window: NSWindow) -> Bool {
    guard !(window is NSPanel) else { return false }
    return window.canBecomeMain
}

@MainActor
private func defaultHasVisibleMainWindow() -> Bool {
    guard let app = NSApp else { return false }
    return app.windows.contains { window in
        guard isMainAppWindow(window), window.isVisible else { return false }
        return !window.isMiniaturized
    }
}

private func discardNotification(_ notification: Notification) {}

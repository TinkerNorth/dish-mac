// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// A page whose being on screen starts or stops work in the engine.
package enum ObservedPage: Equatable {
    /// The Diagnostics source ticks while its page shows.
    case diagnostics
    /// The inspector is armed on one controller while its page shows.
    case inspector(slotId: String)
    /// Settings shows the crash-report row while a log waits, and words the
    /// last update check against a clock that ticks while it shows.
    case settings
    /// The crash report reads the log as it opens.
    case crashReport
    /// Connections scans as it opens, once the Local Network prompt has been
    /// explained; leaving it closes its pairing card and ends any active Moonlight PIN.
    case connections
    /// Home and Controllers tick the live rates while they show.
    case home
    case controllers
    /// Hardware controller settings detail (100% immediate apply — no binding draft).
    case controller(slotId: String)
    /// Dedicated Edit binding route (strictly Draft + Bind/Apply/Unbind).
    case editBinding(slotId: String, preselectedConnectionId: String?)
    /// Configure binding opens a draft of the pad's binding; leaving drops it.
    case configureBinding(slotId: String)
    /// The setup walk opens, pre-answered with a pad or not; leaving drops it.
    case setup(seedSlotId: String?)
    /// "Check the buttons" listens to the pad while its page shows.
    case checkButtons(slotId: String)
    /// "Help support this controller" opens the device while its page shows.
    case helpSupport(deviceKey: String)
    /// "Report a problem" reads the Diagnostics source while it shows, and
    /// asks each live host for its own view as it opens.
    case supportReport
}

/// The pages' lifecycle as intents: a view's `onAppear` and `onDisappear`
/// forward here and do nothing else.
package extension AppModel {

    func pageAppeared(_ page: ObservedPage) {
        switch page {
        case .diagnostics: diagnostics.start()
        case let .inspector(slotId): inspect(slotId: slotId)
        case .settings: showSettings()
        case .crashReport: refreshCrashLogPresence()
        case .connections: setDiscoverySurface(.connections, active: true)
        case .home: showHomeOrControllers(.home)
        case .controllers: showHomeOrControllers(.controllers)
        case let .controller(slotId): showControllerDetail(slotId)
        case let .editBinding(slotId, preselected): showEditBinding(slotId, preselectedConnectionId: preselected)
        case let .configureBinding(slotId): openBindingDraft(slotId: slotId)
        case let .setup(seedSlotId): startSetup(seed: seedSlotId)
        case let .checkButtons(slotId): input.paths.beginButtonCheck(slotId: slotId)
        case let .helpSupport(deviceKey): input.paths.support.begin(deviceKey: deviceKey)
        case .supportReport: openSupportReport()
        }
    }

    /// Leaving the inspector disarms it and stops the mic meter it started.
    func pageDisappeared(_ page: ObservedPage) {
        switch page {
        case .diagnostics: diagnostics.stop()
        case let .inspector(slotId): leaveInspector(slotId: slotId)
        case .settings: updates.clock.hide()
        case .crashReport: break
        case .connections: leaveConnectionsPage()
        case .home: hideHomeOrControllers(.home)
        case .controllers: hideHomeOrControllers(.controllers)
        case .controller: hideControllerDetail()
        case .editBinding: hideEditBinding()
        case .configureBinding: closeBindingDraft()
        case .setup: endSetup()
        case .checkButtons: input.paths.buttonCheck.end()
        case .helpSupport: input.paths.support.end()
        case .supportReport: diagnostics.stop()
        }
    }

    private func showHomeOrControllers(_ surface: DiscoverySurface) {
        telemetry.show()
        setDiscoverySurface(surface, active: true)
    }

    private func hideHomeOrControllers(_ surface: DiscoverySurface) {
        telemetry.hide()
        setDiscoverySurface(surface, active: false)
    }

    private func showControllerDetail(_: String) {
        setDiscoverySurface(.controllerDetail, active: true)
    }

    private func hideControllerDetail() {
        setDiscoverySurface(.controllerDetail, active: false)
    }

    private func showEditBinding(_ slotId: String, preselectedConnectionId: String?) {
        openBindingDraft(slotId: slotId, preselectedConnectionId: preselectedConnectionId)
        setDiscoverySurface(.editBinding, active: true)
    }

    /// Pauses Edit binding discovery when a child page (e.g. `Controller settings`)
    /// is pushed on top without discarding the in-progress binding draft.
    func pauseEditBindingDiscovery() {
        setDiscoverySurface(.editBinding, active: false)
    }

    private func hideEditBinding() {
        closeBindingDraft(force: true)
        setDiscoverySurface(.editBinding, active: false)
    }

    private func leaveConnectionsPage() {
        setDiscoverySurface(.connections, active: false)
        leftConnections()
        cancelActiveMoonlightPin()
        cancelCustomConnection()
    }

    func discardCrashLog() {
        crashLog.discard()
        refreshCrashLogPresence()
    }

    private func showSettings() {
        refreshCrashLogPresence()
        updates.clock.show()
    }

    private func openSupportReport() {
        diagnostics.start()
        reportPreparation.prepare()
    }

    private func leaveInspector(slotId: String) {
        stopInspecting()
        stopMicMeter(slotId: slotId)
    }
}

extension AppModel {

    /// The Diagnostics pages read the source, the flight recorder and the
    /// inspector through the model's facts, never the objects themselves.
    func observeDiagnosticsFacts() {
        diagnostics.statePublisher
            .sink { [weak self] snapshot in
                guard let self, diagnosticsSnapshot != snapshot else { return }
                diagnosticsSnapshot = snapshot
            }
            .store(in: &cancellables)
        diagnosticsLog.statePublisher
            .sink { [weak self] events in
                guard let self, diagnosticsEvents != events else { return }
                diagnosticsEvents = events
            }
            .store(in: &cancellables)
        inspector.statePublisher
            .sink { [weak self] inspection in
                guard let self, inspectionFacts != inspection else { return }
                inspectionFacts = inspection
            }
            .store(in: &cancellables)
        reportPreparation.statePublisher
            .sink { [weak self] preparation in
                guard let self, reportPreparationFacts != preparation else { return }
                reportPreparationFacts = preparation
            }
            .store(in: &cancellables)
    }
}

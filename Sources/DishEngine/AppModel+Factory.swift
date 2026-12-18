// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Composition-root factory helpers for `AppModel`.
extension AppModel {

    /// The dish's Moonlight identity, RSA-2048 born in the keychain: minted
    /// off the main thread, once, and adopted by the gateway (mutual TLS) and
    /// the manager (pairing) when it is ready. A pairing before that fails
    /// as having no identity; a secure call presents no certificate.
    static func mintMoonlightIdentity(into manager: MoonlightConnectionManager, gateway: MoonlightGateway) {
        Task.detached(priority: .utility) {
            guard let identity = MoonlightIdentityStore.loadOrCreate() else { return }
            await MainActor.run {
                gateway.adoptIdentity(identity)
                manager.adoptIdentity(identity)
            }
        }
    }

    /// A manager with no identity yet: the one a test gets, and the one the
    /// production init hands an identity once the keychain has minted it.
    static func defaultMoonlight(defaults: UserDefaults, store: ConnectionStore) -> MoonlightConnectionManager {
        MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil
        )
    }

    /// The update check over the release permalink, or the gateway a test hands in.
    static func updateChecker(
        preferences: UpdatePreferenceStore,
        manifestGateway: ManifestGateway?,
        appVersion: String
    ) -> UpdateChecker {
        UpdateChecker(preferences: preferences, gateway: manifestGateway ?? releaseManifestGateway(), currentVersion: appVersion)
    }

    /// What the Diagnostics page reads, the issues matched against this Mac.
    static func diagnosticsSource(
        wifi: WifiConnectionManager,
        hub: ConnectionHub,
        moonlight: MoonlightConnectionManager,
        census: HidCensusReading?,
        machine: HostMachine
    ) -> DiagnosticsSource {
        DiagnosticsSource(
            wifi: wifi,
            hub: hub,
            moonlight: moonlight,
            census: census ?? IOKitHidCensus(),
            issueHost: IssueHost(model: machine.model, osMajor: machine.osMajor)
        )
    }

    /// The inspector and the feedback bench, telling one outcomes store when
    /// each test starts and ends.
    static func inspectorTests(_ input: GameControllerInput) -> (PadOutcomesStore, FeedbackBenchRunner, InputInspector) {
        let outcomes = PadOutcomesStore()
        let bench = FeedbackBenchRunner(feedback: input.feedback, outcomes: outcomes)
        return (outcomes, bench, InputInspector(processor: input.processor, outcomes: outcomes))
    }

    /// Controller audio over the live HAL, or the ports a test hands in.
    static func audioPipeline(
        hub: ConnectionHub,
        wifi: WifiConnectionManager,
        input: GameControllerInput,
        slots: SlotPreferenceStore,
        dependencies: AudioDependencies?
    ) -> AudioPipeline {
        AudioPipeline(hub: hub, wifi: wifi, input: input, slotPreferences: slots, dependencies: dependencies ?? .live())
    }

    /// The release permalink, read through URLSession.
    static func releaseManifestGateway() -> ManifestGateway {
        guard let url = URL(string: UpdateManifest.latestManifestURLString) else {
            return URLSessionManifestGateway(url: URL(fileURLWithPath: "/dev/null"))
        }
        return URLSessionManifestGateway(url: url)
    }
}

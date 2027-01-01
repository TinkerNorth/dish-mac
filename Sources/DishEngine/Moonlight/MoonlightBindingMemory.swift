// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns remembered Moonlight host interest, pairing trust, app selection,
/// emulated type picks, and standing bindings extracted from `MoonlightConnectionManager`.
@MainActor
final class MoonlightBindingMemory {

    private let store: MoonlightHostStore
    weak var manager: MoonlightConnectionManager?

    init(store: MoonlightHostStore) {
        self.store = store
    }

    var rememberedBindings: [RememberedMoonlightBinding] {
        store.bindings()
    }

    func rememberInterest(_ host: MoonlightHost) {
        guard store.host(id: host.id) == nil else { return }
        rememberPaired(host, paired: false)
    }

    func rememberInterest(hostId: String) {
        guard let host = manager?.hostFor(hostId) else { return }
        rememberInterest(host)
    }

    func rememberApp(hostId: String, appId: String, appName: String) {
        guard var record = store.host(id: hostId) else {
            guard let host = manager?.hostFor(hostId) else { return }
            rememberPaired(host, appId: appId, appName: appName, paired: false)
            return
        }
        record.lastAppId = appId
        record.lastAppName = appName
        store.put(record)
        publishRemembered()
    }

    func rememberedEmulatedType(hostId: String) -> UInt8 {
        MoonlightPadRules.migrateStoredType(store.host(id: hostId)?.emulatedType ?? Int(MoonlightControllerType.auto))
    }

    func setEmulatedType(hostId: String, type: UInt8) {
        guard var record = store.host(id: hostId) else { return }
        record.emulatedType = Int(type)
        store.put(record)
        publishRemembered()
    }

    func rememberedAppId(hostId: String) -> String {
        store.host(id: hostId)?.lastAppId ?? ""
    }

    func rememberedAppName(hostId: String) -> String {
        store.host(id: hostId)?.lastAppName ?? ""
    }

    func rememberBinding(slotId: String, hostId: String, controllerType: Int) {
        store.putBinding(RememberedMoonlightBinding(slotId: slotId, hostId: hostId, controllerType: controllerType))
    }

    func forgetBinding(slotId: String) {
        store.removeBinding(slotId: slotId)
    }

    func rememberPaired(
        _ host: MoonlightHost,
        appId: String? = nil,
        appName: String? = nil,
        paired: Bool,
        answeredUniqueId: String = ""
    ) {
        let known = store.host(id: host.id)
        let isPaired = paired || known?.paired == true
        let isRefused = paired ? false : (known?.refused ?? false)
        var record = RememberedMoonlightHost(host: host, paired: isPaired, refused: isRefused)
        record.uniqueId = answeredUniqueId.isEmpty ? (known?.uniqueId ?? "") : answeredUniqueId
        record.lastAppId = appId ?? known?.lastAppId ?? ""
        record.lastAppName = appName ?? known?.lastAppName ?? ""
        record.emulatedType = known?.emulatedType ?? Int(MoonlightControllerType.auto)
        store.put(record)
        publishRemembered()
    }

    /// Persists that a previously paired host stopped trusting this Mac (or was replaced)
    /// so restarts keep the row on `Needs pairing` instead of `Ready` or `Offline` (R1).
    func noteTrustRevoked(hostId: String) {
        guard var record = store.host(id: hostId), record.paired || !record.refused else { return }
        record.paired = false
        record.refused = true
        store.put(record)
        publishRemembered()
    }

    func keepFirstUniqueId(_ hostId: String, _ info: MoonlightServerInfo) {
        guard var record = store.host(id: hostId), record.uniqueId.isEmpty, !info.uniqueId.isEmpty else { return }
        record.uniqueId = info.uniqueId
        store.put(record)
        publishRemembered()
    }

    func updateLearnedMetadata(hostId: String, info: MoonlightServerInfo) {
        guard var record = store.host(id: hostId) else { return }
        var changed = false
        if record.vendor != info.vendor {
            record.vendor = info.vendor
            changed = true
        }
        if let mac = normalizeMacAddress(info.mac), record.macAddress != mac {
            record.macAddress = mac
            changed = true
        }
        if changed {
            store.put(record)
            publishRemembered()
        }
    }

    func publishRemembered() {
        guard let manager else { return }
        let latest = store.hosts()
        if manager.rememberedHosts != latest {
            manager.rememberedHosts = latest
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns Nintendo carrier pairing, stable monotonic unit assignment, twin-slot
/// logical identity mapping, and carrier fallback arbitration extracted from `InputPaths`.
struct NintendoCarrierArbitrator {

    var carriers: [String: PathCarrier] = [:]
    var lastVisibleByIdentity: [LogicalPadIdentity: String] = [:]
    var nintendoPadUnits: [String: Int] = [:]
    var nintendoCarrierUnits: [String: Int] = [:]
    var nextNintendoUnit: [UInt16: Int] = [:]

    func nintendoPads(productId: UInt16, in pads: [String: PathPad]) -> [String] {
        pads.filter { _, pad in
            let candidate = pad.arrival?.candidate
            return candidate?.vendorId == DirectVendor.nintendo && candidate?.productId == productId
        }.keys.sorted()
    }

    func carrierIds(productId: UInt16) -> [String] {
        carriers.filter { $0.value.productId == productId }.keys.sorted()
    }

    func soleCarrier(of key: String, in pads: [String: PathPad]) -> PathCarrier? {
        guard let candidate = pads[key]?.arrival?.candidate, candidate.vendorId == DirectVendor.nintendo else { return nil }
        let ids = carrierIds(productId: candidate.productId)
        let sure = ids.count == 1 && nintendoPads(productId: candidate.productId, in: pads).count == 1
        return sure ? ids.first.flatMap { carriers[$0] } : nil
    }

    func soleOwner(ofCarrier id: String, in pads: [String: PathPad]) -> String? {
        guard let carrier = carriers[id] else { return nil }
        let owners = nintendoPads(productId: carrier.productId, in: pads)
        let sure = owners.count == 1 && carrierIds(productId: carrier.productId).count == 1
        return sure ? owners.first : nil
    }

    func firstOwner(ofCarrier id: String, in pads: [String: PathPad]) -> String? {
        carriers[id].flatMap { nintendoPads(productId: $0.productId, in: pads).first }
    }

    func carriage(of key: String, in pads: [String: PathPad]) -> OutputCarriage {
        guard let candidate = pads[key]?.arrival?.candidate else { return OutputCarriage(carrierId: nil, rumble: .notCarried) }
        let seats = carrierIds(productId: candidate.productId).compactMap { id in
            carriers[id].map { CarrierSeat(id: id, hasRumble: $0.hasRumble) }
        }
        let sameModel = pads.values.filter { $0.arrival?.candidate.hardwareId == candidate.hardwareId }.count
        let nintendo = candidate.vendorId == DirectVendor.nintendo
        return outputCarriage(model: candidate.model, carriers: nintendo ? seats : [], padsOfModel: sameModel)
    }

    func lanesOfModel(_ productId: UInt16, in pads: [String: PathPad]) -> Int {
        nintendoPads(productId: productId, in: pads).count
    }

    func modelForwardsStandard(productId: UInt16, in pads: [String: PathPad]) -> Bool {
        nintendoPads(productId: productId, in: pads).contains { pads[$0]?.machine.phase == .forwarding(.standard) }
    }

    func carrierForwards(_ id: String, _ carrier: PathCarrier, in pads: [String: PathPad]) -> Bool {
        switch carrier.standing {
        case .waiting: false
        case .followsLanes: modelForwardsStandard(productId: carrier.productId, in: pads)
        case .fellBack: pads[id] != nil || modelForwardsStandard(productId: carrier.productId, in: pads)
        }
    }

    mutating func assignNintendoUnit(forPad key: String, productId: UInt16, in pads: [String: PathPad]) {
        guard nintendoPadUnits[key] == nil else { return }
        let usedByPads = Set(
            pads.compactMap { padKey, pad -> Int? in
                guard padKey != key,
                      let candidate = pad.arrival?.candidate,
                      candidate.vendorId == DirectVendor.nintendo,
                      candidate.productId == productId else { return nil }
                return nintendoPadUnits[padKey]
            }
        )
        let unpairedCarrierUnit = carriers.keys
            .filter { carriers[$0]?.productId == productId }
            .compactMap { nintendoCarrierUnits[$0] }
            .filter { !usedByPads.contains($0) }
            .min()
        nintendoPadUnits[key] = unpairedCarrierUnit ?? allocateNintendoUnit(productId: productId)
    }

    mutating func assignNintendoUnit(forCarrier id: String, productId: UInt16, in pads: [String: PathPad]) {
        guard nintendoCarrierUnits[id] == nil else { return }
        let usedByCarriers = Set(
            carriers.compactMap { carrierId, carrier -> Int? in
                guard carrierId != id, carrier.productId == productId else { return nil }
                return nintendoCarrierUnits[carrierId]
            }
        )
        let unpairedPadUnit = pads.keys
            .filter { padKey in
                guard let candidate = pads[padKey]?.arrival?.candidate else { return false }
                return candidate.vendorId == DirectVendor.nintendo && candidate.productId == productId
            }
            .compactMap { nintendoPadUnits[$0] }
            .filter { !usedByCarriers.contains($0) }
            .min()
        nintendoCarrierUnits[id] = unpairedPadUnit ?? allocateNintendoUnit(productId: productId)
    }

    func padIdentity(forKey key: String, in pads: [String: PathPad]) -> LogicalPadIdentity? {
        guard let candidate = pads[key]?.arrival?.candidate else { return nil }
        if candidate.vendorId == DirectVendor.nintendo {
            let unit = nintendoPadUnits[key] ?? 0
            return LogicalPadIdentity(vendorId: candidate.vendorId, productId: candidate.productId, unitKey: "unit:\(unit)")
        }
        let ordinal = slotIdOrdinal(key)
        let unitKey = candidate.usbDeviceId.map { "usb:\($0):slot:\(ordinal)" } ?? "slot:\(ordinal)"
        return LogicalPadIdentity(vendorId: candidate.vendorId, productId: candidate.productId, unitKey: unitKey)
    }

    func carrierIdentity(forId id: String, carrier: PathCarrier) -> LogicalPadIdentity {
        let unit = nintendoCarrierUnits[id] ?? 0
        return LogicalPadIdentity(vendorId: DirectVendor.nintendo, productId: carrier.productId, unitKey: "unit:\(unit)")
    }

    func visibleSlotIdsByIdentity(
        pads: [String: PathPad],
        showsDirectSlot: (String) -> Bool,
        showsInputSlot: (String) -> Bool
    ) -> [LogicalPadIdentity: String] {
        var visible: [LogicalPadIdentity: String] = [:]
        for key in pads.keys.sorted() where showsDirectSlot(key) {
            if let identity = padIdentity(forKey: key, in: pads) {
                visible[identity] = key
            }
        }
        for id in carriers.keys.sorted() where showsInputSlot(id) {
            if let carrier = carriers[id] {
                visible[carrierIdentity(forId: id, carrier: carrier)] = id
            }
        }
        return visible
    }

    /// Updates carrier standings; returns carriers that newly need a stand-in fallback pad.
    mutating func standCarriers(
        only: String? = nil,
        windowClosed: Bool,
        pads: [String: PathPad]
    ) -> [(String, PathCarrier)] {
        var needsFallback: [(String, PathCarrier)] = []
        for id in carriers.keys.sorted() where only == nil || only == id {
            guard var carrier = carriers[id] else { continue }
            let lanes = lanesOfModel(carrier.productId, in: pads)
            carrier.standing = standCarrier(carrier.standing, lanesOfModel: lanes, windowClosed: windowClosed)
            carriers[id] = carrier
            if carrier.standing == .fellBack, lanes == 0, pads[id] == nil {
                needsFallback.append((id, carrier))
            }
        }
        return needsFallback
    }

    func fallenBackCarrierIds(for candidate: HidPadCandidate) -> [String] {
        guard candidate.vendorId == DirectVendor.nintendo else { return [] }
        return carriers.filter { $0.value.productId == candidate.productId && $0.value.standing == .fellBack }.keys.sorted()
    }

    private mutating func allocateNintendoUnit(productId: UInt16) -> Int {
        let unit = nextNintendoUnit[productId, default: 0]
        nextNintendoUnit[productId] = unit + 1
        return unit
    }
}

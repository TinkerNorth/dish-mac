// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Shared Direct-HID reader seam types (`GameControllerProbe`, `HidPadArrival`,
// `ClaimRefusal`, `HidPadEvents`, `HidPadReading`, `InertHidPadReader`).

import DishCore
import Foundation
import GameController
import IOKit.hid

/// GameController's answer for one device, asked on the main actor.
struct GameControllerProbe: Sendable {
    /// Whether the framework will vend a controller for the device.
    let supports: @MainActor () -> Bool

    /// `GCController.supportsHIDDevice` over a device the reader holds.
    static func live(_ device: IOHIDDevice) -> GameControllerProbe {
        let transfer = UncheckedControllerTransfer(value: device)
        return GameControllerProbe { GCController.supportsHIDDevice(transfer.value) }
    }
}

/// A device the reader opened, as the main actor first hears of it.
struct HidPadArrival {
    let slotId: String
    let lane: HidPadLane
    let probe: GameControllerProbe

    var candidate: HidPadCandidate {
        lane.candidate
    }
}

/// Why macOS would not let Dish open a pad it was asked to read.
package enum ClaimRefusal: Equatable {
    /// Its collections include a keyboard or a mouse, and Dish has no Input
    /// Monitoring permission.
    case inputMonitoring
    /// Another app holds it, or it would not open.
    case busy
}

/// `IOHIDDeviceOpen`'s answer as the user reads it.
func claimRefusal(_ status: IOReturn) -> ClaimRefusal {
    status == kIOReturnNotPermitted ? .inputMonitoring : .busy
}

/// What the reader tells the main actor, each call already on it.
struct HidPadEvents {
    let arrived: @Sendable (HidPadArrival) -> Void
    let removed: @Sendable (_ slotId: String) -> Void
    /// A claimed pad would not open.
    var refused: @Sendable (_ slotId: String, _ refusal: ClaimRefusal) -> Void = ignoreRefusal
}

/// Nobody listening for a refusal.
@Sendable
func ignoreRefusal(_: String, _: ClaimRefusal) {}

/// The reader's seam: IOKit in the app, a fake in tests, nothing at all in
/// a test that builds the composition root.
protocol HidPadReading: AnyObject, Sendable {
    /// Starts reading; each lane publishes through `wiring`.
    func start(wiring: HidPadWiring, events: HidPadEvents)
    /// Stops reading one pad GameController turned out to read.
    func release(slotId: String)
    /// Opens an opt-in pad the user picked Direct for, and starts its output.
    func claim(slotId: String)
    /// Gives an opt-in pad back as it came; it stays open for a later claim.
    func unclaim(slotId: String)
    /// The active controller data changed: a pad that arrives from now on
    /// is classified against it.
    func useServedModels(_ served: ServedDirectModels)
    /// Checks TCC Input Monitoring permission without prompting.
    func checkInputMonitoringAccess(_ completion: @escaping @Sendable (InputMonitoringAccess?) -> Void)
}

extension HidPadReading {
    /// A reader that takes no served row hears the change and does nothing.
    func useServedModels(_: ServedDirectModels) {}

    func checkInputMonitoringAccess(_ completion: @escaping @Sendable (InputMonitoringAccess?) -> Void) {
        completion(nil)
    }
}

/// Reads nothing: the composition root's default outside the app.
final class InertHidPadReader: HidPadReading {
    init() {}

    func start(wiring: HidPadWiring, events: HidPadEvents) {}

    func release(slotId: String) {}

    func claim(slotId: String) {}

    func unclaim(slotId: String) {}
}

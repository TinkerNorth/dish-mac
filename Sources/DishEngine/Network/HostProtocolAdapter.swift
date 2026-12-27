// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Clean protocol adapter boundary (D-98) unifying Satellite, Moonlight /
// Sunshine / Apollo / Vibepollo / Wolf, and future Punktfunk native QUIC/PyroWave
// transports behind one UI-agnostic capability & streaming contract.

import DishCore
import Foundation

/// Capabilities advertised by any PC connection regardless of underlying protocol.
package struct HostAdapterCapabilities: Equatable, Sendable {
    package var proto: HostProtocolKind
    package var vendorLabel: String
    package var maxControllers: Int
    package var supportsCast: Bool
    package var supportsStandaloneSound: Bool
    package var supportsHdr10: Bool
    package var supportsChroma444: Bool
    package var supportsAv1: Bool
    package var supportsPyroWave: Bool
    package var supportsVirtualDisplay: Bool
    package var supportsClipboard: Bool
    package var supportsSleep: Bool
    package var supportsWakeOnLan: Bool

    package init(
        proto: HostProtocolKind,
        vendorLabel: String,
        maxControllers: Int = 4,
        supportsCast: Bool = false,
        supportsStandaloneSound: Bool = false,
        supportsHdr10: Bool = false,
        supportsChroma444: Bool = false,
        supportsAv1: Bool = false,
        supportsPyroWave: Bool = false,
        supportsVirtualDisplay: Bool = false,
        supportsClipboard: Bool = false,
        supportsSleep: Bool = false,
        supportsWakeOnLan: Bool = false
    ) {
        self.proto = proto
        self.vendorLabel = vendorLabel
        self.maxControllers = maxControllers
        self.supportsCast = supportsCast
        self.supportsStandaloneSound = supportsStandaloneSound
        self.supportsHdr10 = supportsHdr10
        self.supportsChroma444 = supportsChroma444
        self.supportsAv1 = supportsAv1
        self.supportsPyroWave = supportsPyroWave
        self.supportsVirtualDisplay = supportsVirtualDisplay
        self.supportsClipboard = supportsClipboard
        self.supportsSleep = supportsSleep
        self.supportsWakeOnLan = supportsWakeOnLan
    }
}

/// Abstract protocol adapter seam implemented by Satellite, Moonlight/GameStream,
/// and Punktfunk native transports so UI and Play Window never branch on wire details.
@MainActor
protocol HostProtocolAdapter: AnyObject {
    var kind: HostProtocolKind { get }
    func capabilities(for connectionId: String) -> HostAdapterCapabilities?
    func startStream(connectionId: String, appId: String, quickSettings: StreamQuickSettings) async
    func stopStream(connectionId: String) async
}

/// Extension point for Punktfunk's native QUIC / PyroWave wire transport once stabilized.
/// Day-1 Punktfunk hosts run cleanly via `--gamestream` through `MoonlightMediaSession`.
protocol PunktfunkTransportAdapter: AnyObject, Sendable {
    var supportsPyroWaveDecoder: Bool { get }
    var supportsNativeControl: Bool { get }
}

/// Day-1 Punktfunk adapter bridging `_punktfunk._udp` hosts over GameStream interop.
final class PunktfunkGameStreamAdapter: PunktfunkTransportAdapter {
    let supportsPyroWaveDecoder = false
    let supportsNativeControl = false
}

package extension HostAdapterCapabilities {
    /// Client-side macOS PyroWave decoder capability (false until a native decoder ships).
    static var supportsPyroWaveDecoder: Bool {
        PunktfunkGameStreamAdapter().supportsPyroWaveDecoder
    }
}

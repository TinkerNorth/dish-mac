// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// D-95 additive `capabilities.host.{screen,sound}` DTOs and combined
// `HostPipelineCapabilities` summary (`contracts/screen-telemetry.json`).

import Foundation

/// Extended `capabilities.host.screen` block (backward-compatible with pre-D-95 Satellites).
public struct HostScreenCapabilities: Decodable, Equatable, Hashable, Sendable {
    public var supported = false
    public var available = false
    public var strategyConfigured: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var strategies: [HostStrategyOption] = []
    public var virtualDisplayDriver: HostVirtualDisplayDriver?
    public var hdrMode: ScreenHdrMode?
    public var hdr10Supported: Bool?
    public var matchClientMode: Bool?
    public var refreshMultiplier: String?
    public var blankPhysicalSupported: Bool?
    public var blankPhysicalEnabled: Bool?
    public var encoderName: String?
    public var softwareEncoder: Bool?
    public var displays: [HostDisplayInfo] = []
    public var codecs: [ScreenVideoCodec] = []
    public var chroma444 = false
    public var pyrowave = false
    public var maxAudioChannels: Int = ScreenMediaConstants.audioChannels
    public var librarySupported = false
    public var forceCloseSupported = false
    public var virtualDisplayMaxWidth: Int?
    public var virtualDisplayMaxHeight: Int?
    public var virtualDisplayMaxRefreshHz: Int?
    public var physicalMaxRefreshHz: Int?
    public var liveReconfigureSupported = false
    public var pacingModes: [String] = []

    public init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        strategies: [HostStrategyOption] = [],
        virtualDisplayDriver: HostVirtualDisplayDriver? = nil,
        hdrMode: ScreenHdrMode? = nil,
        hdr10Supported: Bool? = nil,
        matchClientMode: Bool? = nil,
        refreshMultiplier: String? = nil,
        blankPhysicalSupported: Bool? = nil,
        blankPhysicalEnabled: Bool? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool? = nil,
        displays: [HostDisplayInfo] = [],
        codecs: [ScreenVideoCodec] = [],
        chroma444: Bool = false,
        pyrowave: Bool = false,
        maxAudioChannels: Int = ScreenMediaConstants.audioChannels,
        librarySupported: Bool = false,
        forceCloseSupported: Bool = false,
        virtualDisplayMaxWidth: Int? = nil,
        virtualDisplayMaxHeight: Int? = nil,
        virtualDisplayMaxRefreshHz: Int? = nil,
        physicalMaxRefreshHz: Int? = nil,
        liveReconfigureSupported: Bool = false,
        pacingModes: [String] = []
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.virtualDisplayDriver = virtualDisplayDriver
        self.hdrMode = hdrMode
        self.hdr10Supported = hdr10Supported
        self.matchClientMode = matchClientMode
        self.refreshMultiplier = refreshMultiplier
        self.blankPhysicalSupported = blankPhysicalSupported
        self.blankPhysicalEnabled = blankPhysicalEnabled
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.displays = displays
        self.codecs = codecs
        self.chroma444 = chroma444
        self.pyrowave = pyrowave
        self.maxAudioChannels = maxAudioChannels
        self.librarySupported = librarySupported
        self.forceCloseSupported = forceCloseSupported
        self.virtualDisplayMaxWidth = virtualDisplayMaxWidth
        self.virtualDisplayMaxHeight = virtualDisplayMaxHeight
        self.virtualDisplayMaxRefreshHz = virtualDisplayMaxRefreshHz
        self.physicalMaxRefreshHz = physicalMaxRefreshHz
        self.liveReconfigureSupported = liveReconfigureSupported
        self.pacingModes = pacingModes
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies
        case virtualDisplayDriver, hdrMode, hdr10Supported, matchClientMode
        case refreshMultiplier, blankPhysicalSupported, blankPhysicalEnabled
        case encoderName, softwareEncoder, displays
        case codecs, chroma444, pyrowave, maxAudioChannels, librarySupported, forceCloseSupported
        case virtualDisplayMaxWidth, virtualDisplayMaxHeight, virtualDisplayMaxRefreshHz, physicalMaxRefreshHz
        case liveReconfigureSupported, pacingModes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .strategyConfigured)
        strategyActive = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .strategyActive)
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        virtualDisplayDriver = try? container.decodeIfPresent(HostVirtualDisplayDriver.self, forKey: .virtualDisplayDriver)
        hdrMode = try container.decodeIfPresent(ScreenHdrMode.self, forKey: .hdrMode)
        hdr10Supported = try container.decodeIfPresent(Bool.self, forKey: .hdr10Supported)
        matchClientMode = try container.decodeIfPresent(Bool.self, forKey: .matchClientMode)
        refreshMultiplier = try container.decodeIfPresent(String.self, forKey: .refreshMultiplier)
        blankPhysicalSupported = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalSupported)
        blankPhysicalEnabled = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalEnabled)
        let rawEncoder = try container.decodeIfPresent(String.self, forKey: .encoderName)
        encoderName = (rawEncoder?.isEmpty ?? true) ? nil : rawEncoder
        softwareEncoder = try container.decodeIfPresent(Bool.self, forKey: .softwareEncoder)
        displays = (try? container.decodeIfPresent([HostDisplayInfo].self, forKey: .displays)) ?? []
        let rawCodecs = (try? container.decodeIfPresent([String].self, forKey: .codecs)) ?? []
        codecs = rawCodecs.compactMap(ScreenVideoCodec.init(rawValue:))
        chroma444 = try container.decodeIfPresent(Bool.self, forKey: .chroma444) ?? false
        pyrowave = try container.decodeIfPresent(Bool.self, forKey: .pyrowave) ?? false
        maxAudioChannels = try container.decodeIfPresent(Int.self, forKey: .maxAudioChannels) ?? ScreenMediaConstants.audioChannels
        librarySupported = try container.decodeIfPresent(Bool.self, forKey: .librarySupported) ?? false
        forceCloseSupported = try container.decodeIfPresent(Bool.self, forKey: .forceCloseSupported) ?? false
        virtualDisplayMaxWidth = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxWidth)
        virtualDisplayMaxHeight = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxHeight)
        virtualDisplayMaxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxRefreshHz)
        physicalMaxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .physicalMaxRefreshHz)
        liveReconfigureSupported = try container.decodeIfPresent(Bool.self, forKey: .liveReconfigureSupported) ?? false
        pacingModes = (try? container.decodeIfPresent([String].self, forKey: .pacingModes)) ?? []
    }

    /// True when the host advertised any D-95 / D-103 strategy, ceiling, or encoder metadata.
    public var hasStrategyMetadata: Bool {
        strategyActive != nil
            || strategyConfigured != nil
            || hdrMode != nil
            || hdr10Supported != nil
            || softwareEncoder != nil
            || encoderName != nil
            || virtualDisplayDriver != nil
            || virtualDisplayMaxWidth != nil
            || virtualDisplayMaxHeight != nil
            || virtualDisplayMaxRefreshHz != nil
            || physicalMaxRefreshHz != nil
            || liveReconfigureSupported
            || !pacingModes.isEmpty
    }
}

/// Extended `capabilities.host.sound` block (backward-compatible with pre-D-95 Satellites).
public struct HostSoundCapabilities: Decodable, Equatable, Hashable, Sendable {
    public var supported = false
    public var available = false
    public var strategyConfigured: ScreenSoundStrategy?
    public var strategyActive: ScreenSoundStrategy?
    public var strategies: [HostStrategyOption] = []
    public var periodMs: Double?
    public var maxChannels: Int = ScreenMediaConstants.audioChannels

    public init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: ScreenSoundStrategy? = nil,
        strategyActive: ScreenSoundStrategy? = nil,
        strategies: [HostStrategyOption] = [],
        periodMs: Double? = nil,
        maxChannels: Int = ScreenMediaConstants.audioChannels
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.periodMs = periodMs
        self.maxChannels = maxChannels
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies, periodMs, maxChannels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .strategyConfigured)
        strategyActive = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .strategyActive)
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        periodMs = try container.decodeIfPresent(Double.self, forKey: .periodMs)
        maxChannels = try container.decodeIfPresent(Int.self, forKey: .maxChannels) ?? ScreenMediaConstants.audioChannels
    }

    public var hasStrategyMetadata: Bool {
        strategyActive != nil || strategyConfigured != nil
    }
}

/// Host power capabilities (`capabilities.host.power`, Protocol 7 / D-101).
public struct HostPowerCapabilities: Decodable, Equatable, Hashable, Sendable {
    public var sleepSupported = false
    public var sleepAllowed = false

    public init(sleepSupported: Bool = false, sleepAllowed: Bool = false) {
        self.sleepSupported = sleepSupported
        self.sleepAllowed = sleepAllowed
    }

    private enum CodingKeys: String, CodingKey { case sleepSupported, sleepAllowed }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sleepSupported = try container.decodeIfPresent(Bool.self, forKey: .sleepSupported) ?? false
        sleepAllowed = try container.decodeIfPresent(Bool.self, forKey: .sleepAllowed) ?? false
    }
}

/// Concise combined host pipeline summary carried on `ScreenAccessFacts`
/// for `Connection Detail › Screen and sound › Host pipeline`.
public struct HostPipelineCapabilities: Equatable, Hashable, Sendable {
    public var strategyConfigured: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var hdrMode: ScreenHdrMode?
    public var hdr10Supported: Bool?
    public var encoderName: String?
    public var softwareEncoder: Bool
    public var soundStrategyConfigured: ScreenSoundStrategy?
    public var soundStrategyActive: ScreenSoundStrategy?
    public var driverInstalled: Bool?
    public var virtualDisplayDriverId: String?
    public var soundPeriodMs: Double?
    public var codecs: [ScreenVideoCodec]
    public var chroma444: Bool
    public var pyrowave: Bool
    public var maxAudioChannels: Int
    public var virtualDisplayMaxWidth: Int?
    public var virtualDisplayMaxHeight: Int?
    public var virtualDisplayMaxRefreshHz: Int?
    public var physicalMaxRefreshHz: Int?
    public var liveReconfigureSupported: Bool
    public var pacingModes: [String]

    public init(
        strategyConfigured: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        hdrMode: ScreenHdrMode? = nil,
        hdr10Supported: Bool? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool = false,
        soundStrategyConfigured: ScreenSoundStrategy? = nil,
        soundStrategyActive: ScreenSoundStrategy? = nil,
        driverInstalled: Bool? = nil,
        virtualDisplayDriverId: String? = nil,
        soundPeriodMs: Double? = nil,
        codecs: [ScreenVideoCodec] = [],
        chroma444: Bool = false,
        pyrowave: Bool = false,
        maxAudioChannels: Int = ScreenMediaConstants.audioChannels,
        virtualDisplayMaxWidth: Int? = nil,
        virtualDisplayMaxHeight: Int? = nil,
        virtualDisplayMaxRefreshHz: Int? = nil,
        physicalMaxRefreshHz: Int? = nil,
        liveReconfigureSupported: Bool = false,
        pacingModes: [String] = []
    ) {
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.hdrMode = hdrMode
        self.hdr10Supported = hdr10Supported
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.soundStrategyConfigured = soundStrategyConfigured
        self.soundStrategyActive = soundStrategyActive
        self.driverInstalled = driverInstalled
        self.virtualDisplayDriverId = virtualDisplayDriverId
        self.soundPeriodMs = soundPeriodMs
        self.codecs = codecs
        self.chroma444 = chroma444
        self.pyrowave = pyrowave
        self.maxAudioChannels = maxAudioChannels
        self.virtualDisplayMaxWidth = virtualDisplayMaxWidth
        self.virtualDisplayMaxHeight = virtualDisplayMaxHeight
        self.virtualDisplayMaxRefreshHz = virtualDisplayMaxRefreshHz
        self.physicalMaxRefreshHz = physicalMaxRefreshHz
        self.liveReconfigureSupported = liveReconfigureSupported
        self.pacingModes = pacingModes
    }
}

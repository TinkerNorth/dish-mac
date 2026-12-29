// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Satellite live audio stream state surfaced inside the Play Command Overlay Audio stream popover.
package struct PlayAudioStreamFacts: Equatable, Sendable {
    package var receivingSound: Bool
    package var locallyMuted: Bool
    package var channels: Int
    package var capturedChannels: Int?
    package var isPcm16: Bool
    package var bitrateKbps: Int?
    package var activeStrategy: ScreenSoundStrategy?
    package var strategyLockedByHost: Bool
    package var hostPeriodMs: Double?
    package var castTargetName: String?
    package var outputDeviceName: String
    package var outputDeviceMaxChannels: Int
    package var localBufferFrames: Int
    package var supportsDualAudioRoute: Bool
    package var audioRouteV8: MultiStreamAudioRoute
    package var hasSavedAudioOverride: Bool

    package init(
        receivingSound: Bool = false,
        locallyMuted: Bool = false,
        channels: Int = ScreenMediaConstants.audioChannels,
        capturedChannels: Int? = nil,
        isPcm16: Bool = false,
        bitrateKbps: Int? = nil,
        activeStrategy: ScreenSoundStrategy? = nil,
        strategyLockedByHost: Bool = false,
        hostPeriodMs: Double? = nil,
        castTargetName: String? = nil,
        outputDeviceName: String = "",
        outputDeviceMaxChannels: Int = ScreenMediaConstants.audioChannels,
        localBufferFrames: Int = ScreenMediaConstants.audioFrameSamples,
        supportsDualAudioRoute: Bool = false,
        audioRouteV8: MultiStreamAudioRoute = .withStream,
        hasSavedAudioOverride: Bool = false
    ) {
        self.receivingSound = receivingSound
        self.locallyMuted = locallyMuted
        self.channels = channels
        self.capturedChannels = capturedChannels
        self.isPcm16 = isPcm16
        self.bitrateKbps = bitrateKbps
        self.activeStrategy = activeStrategy
        self.strategyLockedByHost = strategyLockedByHost
        self.hostPeriodMs = hostPeriodMs
        self.castTargetName = castTargetName
        self.outputDeviceName = outputDeviceName
        self.outputDeviceMaxChannels = outputDeviceMaxChannels
        self.localBufferFrames = localBufferFrames
        self.supportsDualAudioRoute = supportsDualAudioRoute
        self.audioRouteV8 = audioRouteV8
        self.hasSavedAudioOverride = hasSavedAudioOverride
    }
}

/// Pure input bundle for projecting Satellite `PlayWindowFacts`.
struct SatellitePlayWindowInputs {
    let activeId: String?
    let isCurrentlyOpen: Bool
    let holdingVideoHere: Bool
    let activeSnap: PcScreenSnapshot?
    let activeState: ScreenStateResponse?
    let isLinkFaltering: Bool
    let pcName: String
    let telemetry: ScreenMediaTelemetry
    let v8Stream: ActiveV8StreamState?
    let sessionModeOverride: ScreenSessionMode?
    let quickSettings: StreamQuickSettings
    let liveReconfigureState: StreamLiveReconfigureState
    let liveReconfigureHelperNote: String?
    let hostCapabilities: StreamHostCapabilityGate
    let displayMetrics: ScreenDisplayMetrics
    let clipboardSyncEnabled: Bool
    let swapCommandControl: Bool
    let audioStream: PlayAudioStreamFacts
    let activeDiagnostic: StreamActiveDiagnostic?
    let multiStreamInfoBanner: String?
    let multiStreamConflict: MultiStreamConflictNotice?
}

/// Pure input bundle for projecting Moonlight `PlayWindowFacts`.
struct MoonlightPlayWindowInputs {
    let currentWindow: PlayWindowFacts
    let context: MoonlightPlayContext
    let quickSettings: StreamQuickSettings
    let liveReconfigureState: StreamLiveReconfigureState
    let liveReconfigureHelperNote: String?
    let hostCapabilities: StreamHostCapabilityGate
    let displayMetrics: ScreenDisplayMetrics
    let clipboardSyncEnabled: Bool
    let swapCommandControl: Bool
    let userLocalSoundMuted: Bool
    let outputInfo: ScreenOutputDeviceInfo
    let hasSavedAudioOverride: Bool
    let activeDiagnostic: StreamActiveDiagnostic?
}

/// Stateless projector synthesizing `PlayWindowFacts` for Satellite and Moonlight sessions.
enum ScreenPlayWindowProjector {

    static func makeInitialMoonlightFacts(
        context: MoonlightPlayContext,
        sessionModeOverride: ScreenSessionMode?,
        hostCapabilities: StreamHostCapabilityGate,
        displayMetrics: ScreenDisplayMetrics,
        clipboardSyncEnabled: Bool,
        swapCommandControl: Bool
    ) -> PlayWindowFacts {
        let preferredMode: ScreenSessionMode? = switch context.quickSettings.sessionMode {
        case .auto: nil
        case .game: .game
        case .desktop: .desktop
        }
        let mode = sessionModeOverride ?? preferredMode ?? (context.isDesktop ? .desktop : .game)
        return PlayWindowFacts(
            isOpen: true,
            connectionId: context.hostId,
            pcName: context.pcName,
            appId: context.appId,
            appName: context.appName,
            isDesktop: context.isDesktop,
            isStarting: false,
            isStoppedResponding: false,
            isCaptureBlocked: false,
            hasFirstPicture: false,
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            sessionMode: mode,
            isMoonlight: true,
            switchableApps: context.switchableApps,
            quickSettings: context.quickSettings,
            liveReconfigureState: .idle,
            liveReconfigureHelperNote: nil,
            hostCapabilities: hostCapabilities,
            displayMetrics: displayMetrics,
            clipboardSyncEnabled: clipboardSyncEnabled,
            swapCommandControl: swapCommandControl,
            audioStream: PlayAudioStreamFacts(receivingSound: true, locallyMuted: false)
        )
    }

    static func projectMoonlight(_ input: MoonlightPlayWindowInputs) -> PlayWindowFacts {
        var next = input.currentWindow
        next.isOpen = true
        next.isMoonlight = true
        next.connectionId = input.context.hostId
        next.pcName = input.context.pcName
        next.appId = input.context.appId
        next.appName = input.context.appName
        next.isDesktop = input.context.isDesktop
        next.switchableApps = input.context.switchableApps
        next.quickSettings = input.quickSettings
        next.liveReconfigureState = input.liveReconfigureState
        next.liveReconfigureHelperNote = input.liveReconfigureHelperNote
        next.hostCapabilities = input.hostCapabilities
        next.displayMetrics = input.displayMetrics
        next.clipboardSyncEnabled = input.clipboardSyncEnabled
        next.swapCommandControl = input.swapCommandControl
        next.audioRoute = input.userLocalSoundMuted ? .off : .picture
        next.audioOn = input.userLocalSoundMuted ? .none : .selfDevice
        next.audioStream.receivingSound = true
        next.audioStream.locallyMuted = input.userLocalSoundMuted
        next.audioStream.outputDeviceName = input.outputInfo.name
        next.audioStream.outputDeviceMaxChannels = input.outputInfo.maxChannels
        next.audioStream.localBufferFrames = input.outputInfo.bufferFrames
        next.audioStream.channels = input.context.quickSettings.soundFormat.requestedChannels(
            outputMaxChannels: input.outputInfo.maxChannels
        )
        next.audioStream.hasSavedAudioOverride = input.hasSavedAudioOverride
        next.activeDiagnostic = input.activeDiagnostic
        return next
    }

    static func projectSatellite(_ input: SatellitePlayWindowInputs) -> PlayWindowFacts {
        let state = input.activeState
        let currentApp = state?.app
        let appRecord = currentApp.flatMap { cur in state?.apps.first { $0.id == cur.id } }
        let closingName = input.activeSnap?.closingAppId.flatMap { cid in state?.apps.first { $0.id == cid }?.name }
        let isDesktop = (appRecord?.kind ?? .desktop) == .desktop
        let effectiveMode = input.sessionModeOverride ?? state?.sessionMode ?? (isDesktop ? .desktop : .game)
        var facts = PlayWindowFacts(
            isOpen: input.isCurrentlyOpen && input.holdingVideoHere,
            connectionId: input.holdingVideoHere ? input.activeId : nil,
            pcName: input.pcName,
            appId: currentApp?.id,
            appName: appRecord?.name ?? "",
            isDesktop: isDesktop,
            isStarting: currentApp?.state == .starting,
            isStoppedResponding: input.telemetry.isStalled || input.isLinkFaltering,
            isCaptureBlocked: input.telemetry.isCaptureBlocked,
            hasFirstPicture: input.telemetry.hasFirstPicture,
            closingAppName: closingName,
            stillRunningAppId: input.activeSnap?.stillRunningAppId,
            stillRunningAppName: input.activeSnap?.stillRunningAppName,
            audioRoute: state?.audio.route,
            audioOn: state?.audio.on ?? .none,
            hostSoundSupported: input.activeSnap?.access.hostSoundSupported ?? true,
            couldntPlaySound: input.activeSnap?.couldntPlaySound ?? false,
            soundOffBannerActive: input.activeSnap?.soundOffBannerActive ?? false,
            telemetry: input.telemetry,
            sessionMode: effectiveMode,
            isMoonlight: false,
            switchableApps: state?.apps ?? [],
            quickSettings: input.quickSettings,
            liveReconfigureState: input.liveReconfigureState,
            liveReconfigureHelperNote: input.liveReconfigureHelperNote,
            hostCapabilities: input.hostCapabilities,
            displayMetrics: input.displayMetrics,
            clipboardSyncEnabled: input.clipboardSyncEnabled,
            swapCommandControl: input.swapCommandControl,
            audioStream: input.audioStream,
            activeDiagnostic: input.activeDiagnostic
        )
        applyMultiStreamFields(&facts, input: input)
        return facts
    }

    private static func applyMultiStreamFields(_ facts: inout PlayWindowFacts, input: SatellitePlayWindowInputs) {
        let state = input.activeState
        let v8Id = input.v8Stream?.streamId
        let selfStream = state?.streams.first(where: { $0.isSelf || (v8Id != nil && $0.id == v8Id) })
            ?? input.v8Stream?.details
        facts.streamId = v8Id ?? selfStream?.id ?? state?.stream?.id
        facts.inputControlMode = selfStream?.inputMode
        facts.playerSlot = selfStream?.playerSlot
        facts.activeDisplayId = selfStream?.displayId
        facts.displays = state?.displays ?? []
        facts.streams = state?.streams ?? []
        facts.roster = state?.roster ?? []
        facts.panicMuteActive = state?.multiStream?.panicMuteActive ?? false
        facts.multiStreamInfoBanner = input.multiStreamInfoBanner ?? selfStream?.degradationReason
        facts.callerRole = state?.multiStream?.callerRole ?? .guest
        facts.isMultiStreamEnabled = state?.multiStream?.enabled == true
        let meta = state?.multiStream
        facts.activeViewerCount = max(
            1,
            meta?.activeViewerCount ?? 0,
            meta?.activeStreamCount ?? 0,
            state?.streams.count ?? 0
        )
        facts.multiStreamConflict = input.multiStreamConflict
    }
}

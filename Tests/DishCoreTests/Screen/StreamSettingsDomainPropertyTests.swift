// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Deterministic property verification of `StreamSettingsDomain` and
/// `StreamSettingsCascade` guaranteeing strict D-110 Video/Audio domain
/// isolation, bitrate clamping, and deterministic 3-tier precedence.
final class StreamSettingsDomainPropertyTests: XCTestCase {

    func testVideoAndAudioDomainIsolationAcrossTwoThousandRandomTrials() {
        let seed = PropGen.defaultSeed() ^ 0x578E_A407
        var gen = PropGen(seed: seed)

        for seq in 0 ..< 2000 {
            let base = randomOverride(&gen)
            let patch = randomOverride(&gen)
            let ctx: (String) -> String = { PropGen.failureContext(seed: seed, sequence: seq, trace: [], message: $0) }

            let onlyVideo = base.replacingVideo(from: patch)
            XCTAssertEqual(onlyVideo.soundFormat, base.soundFormat, ctx("replacingVideo mutated soundFormat"))
            XCTAssertEqual(onlyVideo.soundStrategy, base.soundStrategy, ctx("replacingVideo mutated soundStrategy"))
            XCTAssertEqual(onlyVideo.resolution, patch.resolution, ctx("replacingVideo resolution"))
            XCTAssertEqual(onlyVideo.codec, patch.codec, ctx("replacingVideo codec"))

            let onlyAudio = base.replacingAudio(from: patch)
            XCTAssertEqual(onlyAudio.resolution, base.resolution, ctx("replacingAudio mutated resolution"))
            XCTAssertEqual(onlyAudio.refresh, base.refresh, ctx("replacingAudio mutated refresh"))
            XCTAssertEqual(onlyAudio.maxBitrateKbps, base.maxBitrateKbps, ctx("replacingAudio mutated bitrate"))
            XCTAssertEqual(onlyAudio.hdr, base.hdr, ctx("replacingAudio mutated hdr"))
            XCTAssertEqual(onlyAudio.pacingMode, base.pacingMode, ctx("replacingAudio mutated pacingMode"))
            XCTAssertEqual(onlyAudio.codec, base.codec, ctx("replacingAudio mutated codec"))
            XCTAssertEqual(onlyAudio.color, base.color, ctx("replacingAudio mutated color"))
            XCTAssertEqual(onlyAudio.displayStrategy, base.displayStrategy, ctx("replacingAudio mutated displayStrategy"))
            XCTAssertEqual(onlyAudio.sessionMode, base.sessionMode, ctx("replacingAudio mutated sessionMode"))
            XCTAssertEqual(onlyAudio.soundFormat, patch.soundFormat, ctx("replacingAudio soundFormat"))
            XCTAssertEqual(onlyAudio.soundStrategy, patch.soundStrategy, ctx("replacingAudio soundStrategy"))

            let clearedVideo = base.clearingVideo()
            XCTAssertFalse(clearedVideo.hasVideoOverrides, ctx("clearingVideo still has video overrides"))
            XCTAssertEqual(clearedVideo.hasAudioOverride, base.hasAudioOverrides, ctx("clearingVideo changed audio overrides"))

            let clearedAudio = base.clearingAudio()
            XCTAssertFalse(clearedAudio.hasAudioOverrides, ctx("clearingAudio still has audio overrides"))
            XCTAssertEqual(clearedAudio.hasVideoOverrides, base.hasVideoOverrides, ctx("clearingAudio changed video overrides"))

            assertCascadePrecedence(global: randomQuick(&gen), pc: base, app: patch, ctx: ctx)
        }
    }

    private func assertCascadePrecedence(
        global: StreamQuickSettings,
        pc: StreamSettingsOverride,
        app: StreamSettingsOverride,
        ctx: (String) -> String
    ) {
        let resolved = StreamSettingsCascade.resolve(global: global, pc: pc, app: app)
        XCTAssertEqual(resolved.resolution, app.resolution ?? pc.resolution ?? global.resolution, ctx("cascade resolution"))
        XCTAssertEqual(resolved.codec, app.codec ?? pc.codec ?? global.codec, ctx("cascade codec"))
        XCTAssertEqual(resolved.soundFormat, app.soundFormat ?? pc.soundFormat ?? global.soundFormat, ctx("cascade soundFormat"))
        XCTAssertEqual(resolved.soundStrategy, app.soundStrategy ?? pc.soundStrategy ?? global.soundStrategy, ctx("cascade soundStrategy"))
        if resolved.maxBitrateKbps != 0 {
            XCTAssertGreaterThanOrEqual(resolved.maxBitrateKbps, StreamQuickSettings.minManualBitrateMbps * 1000, ctx("min bitrate clamp"))
            XCTAssertLessThanOrEqual(resolved.maxBitrateKbps, StreamQuickSettings.maxManualBitrateMbps * 1000, ctx("max bitrate clamp"))
        }
        var roundTrip = resolved
        roundTrip.videoSettings = resolved.videoSettings
        roundTrip.audioSettings = resolved.audioSettings
        XCTAssertEqual(roundTrip, resolved, ctx("video/audio settings round-trip"))
        let diff = StreamSettingsOverride.diff(from: global, to: resolved)
        XCTAssertEqual(diff.applied(to: global), resolved, ctx("override diff round-trip"))
    }

    private func randomOverride(_ gen: inout PropGen) -> StreamSettingsOverride {
        StreamSettingsOverride(
            resolution: gen.nextBool() ? gen.pick(from: StreamResolutionPreset.allCases) : nil,
            refresh: gen.nextBool() ? gen.pick(from: StreamRefreshPreset.allCases) : nil,
            maxBitrateKbps: gen.nextBool() ? gen.nextInt(in: -1000 ... 300_000) : nil,
            hdr: gen.nextBool() ? gen.pick(from: StreamHdrPreference.allCases) : nil,
            pacingMode: gen.nextBool() ? gen.pick(from: ScreenFramePacingMode.allCases) : nil,
            codec: gen.nextBool() ? gen.pick(from: StreamCodecPreference.allCases) : nil,
            color: gen.nextBool() ? gen.pick(from: StreamColorPreference.allCases) : nil,
            soundFormat: gen.nextBool() ? gen.pick(from: StreamSoundFormatPreference.allCases) : nil,
            soundStrategy: gen.nextBool() ? gen.pick(from: StreamSoundStrategyPreference.allCases) : nil,
            displayStrategy: gen.nextBool() ? gen.pick(from: StreamDisplayStrategyPreference.allCases) : nil,
            sessionMode: gen.nextBool() ? gen.pick(from: StreamSessionModePreference.allCases) : nil
        )
    }

    private func randomQuick(_ gen: inout PropGen) -> StreamQuickSettings {
        StreamQuickSettings(
            resolution: gen.pick(from: StreamResolutionPreset.allCases),
            refresh: gen.pick(from: StreamRefreshPreset.allCases),
            maxBitrateKbps: gen.nextInt(in: 0 ... 250_000),
            hdr: gen.pick(from: StreamHdrPreference.allCases),
            pacingMode: gen.pick(from: ScreenFramePacingMode.allCases),
            codec: gen.pick(from: StreamCodecPreference.allCases),
            color: gen.pick(from: StreamColorPreference.allCases),
            soundFormat: gen.pick(from: StreamSoundFormatPreference.allCases),
            soundStrategy: gen.pick(from: StreamSoundStrategyPreference.allCases),
            displayStrategy: gen.pick(from: StreamDisplayStrategyPreference.allCases),
            sessionMode: gen.pick(from: StreamSessionModePreference.allCases)
        )
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Isolated 4 Hz / 1 Hz live telemetry leaf views (D-82): reading
/// `diagnosticsStore.telemetryFacts`, `connections.hostTelemetry`, and `playSession.telemetry`
/// strictly inside these leaf bodies prevents parent card grids from invalidating.
struct LiveTelemetryFooter: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    private let words = L10n.app

    var body: some View {
        let footer = telemetryFooter(diagnosticsStore.telemetryFacts, words: words)
        TelemetryFooter(rates: footer.rates, total: footer.total)
    }
}

struct BindingRatesLeaf: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(ConnectionsStore.self) var connections

    let context: BindingCardLiveRatesContext

    private let words = L10n.app

    var body: some View {
        let rate = bindingCardLiveRates(
            context: context,
            telemetry: diagnosticsStore.telemetryFacts,
            hostTelemetry: connections.hostTelemetry,
            words: words
        )
        HomeBindingRatesValue(reading: rate)
    }
}

struct PcDetailTelemetryLeaf: View {
    @Environment(ConnectionsStore.self) var connections

    let connectionId: String
    let isMoonlight: Bool

    private let words = L10n.app

    var body: some View {
        let rows = pcDetailLiveTelemetryRows(
            connectionId: connectionId,
            isMoonlight: isMoonlight,
            telemetry: connections.hostTelemetry,
            words: words
        )
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                SectionHeader(title: words.liveTelemetry)
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    ForEach(rows) { row in
                        HStack {
                            Text(row.label)
                                .dishFont(.detail)
                                .foregroundColor(DishTheme.muted)
                            Spacer()
                            Text(row.value)
                                .dishFont(.monoDetail, tabular: true)
                                .foregroundColor(DishTheme.onSurface)
                        }
                    }
                }
                .padding(DishSpace.cardInset)
                .background(RoundedRectangle(cornerRadius: DishSize.cardRadius).fill(DishTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: DishSize.cardRadius).stroke(DishTheme.cardStroke, lineWidth: DishSize.hairline))
            }
        }
    }
}

struct ControllerCardLinkLeaf: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore

    let slotId: String
    let family: PadFamily

    var body: some View {
        Text(controllerCardLinkText(slotId: slotId, family: family, telemetry: diagnosticsStore.telemetryFacts))
            .dishFont(.mono)
            .foregroundColor(DishTheme.muted)
    }
}

struct ControllerCardMotionLeaf: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore

    let slotId: String
    let hasMotion: Bool

    private let words = L10n.app

    var body: some View {
        let motion = controllerCardMotionText(
            slotId: slotId,
            hasMotion: hasMotion,
            telemetry: diagnosticsStore.telemetryFacts,
            words: words
        )
        if let motion {
            Text(motion)
                .dishFont(.mono, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

struct ControllerCardReportingBorderLeaf: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore

    let slotId: String

    var body: some View {
        let stroke = controllerCardStrokeColor(slotId: slotId, telemetry: diagnosticsStore.telemetryFacts)
        RoundedRectangle(cornerRadius: DishSize.cardRadius)
            .stroke(stroke, lineWidth: DishSize.hairline)
            .animation(.easeOut(duration: 0.2), value: stroke)
            .allowsHitTesting(false)
    }
}

struct PcCardSessionValueLeaf: View {
    @Environment(ConnectionsStore.self) var connections

    let connectionId: String
    let context: PcCardLiveSessionContext

    private let words = L10n.app

    var body: some View {
        let value = pcCardLiveSessionValue(
            connectionId: connectionId,
            context: context,
            telemetry: connections.hostTelemetry,
            words: words
        )
        Text(value)
            .dishFont(.detail, tabular: true)
            .foregroundColor(context.baseTone)
            .lineLimit(1)
            .help(value)
    }
}

struct LiveStreamingPillLeaf: View {
    @Environment(ConnectionsStore.self) var connections

    let baseState: StreamingPillState
    let actions: ShellHeader.Actions
    let mic: MicChipState?

    private let words = L10n.app

    var body: some View {
        let enriched = streamingPillWithTelemetry(baseState, telemetry: connections.hostTelemetry, words: words)
        StreamingPill(state: enriched, actions: actions, mic: mic)
    }
}

struct PcDetailLatencyLeaf: View {
    @Environment(ConnectionsStore.self) var connections

    let connectionId: String
    let live: LinkState

    private let words = L10n.app

    var body: some View {
        let suffix = pcDetailLiveStatusSuffix(connectionId: connectionId, live: live, telemetry: connections.hostTelemetry, words: words)
        if let suffix {
            Text(suffix)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

struct PcDetailPictureLeaf: View {
    @Environment(PlaySessionStore.self) var playSession

    let label: String

    private let words = L10n.app

    var body: some View {
        let figures = screenPictureFiguresText(playSession.telemetry, words: words)
        if let figures {
            HStack {
                Text(label)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                Text(figures)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.onSurface)
            }
        }
    }
}

struct DestinationLatencyLeaf: View {
    @Environment(ConnectionsStore.self) var connections

    let connectionId: String
    let showsLatency: Bool

    private let words = L10n.app

    var body: some View {
        let latency = destinationLiveLatency(
            connectionId: connectionId,
            showsLatency: showsLatency,
            telemetry: connections.hostTelemetry,
            words: words
        )
        if let latency {
            Text(latency)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

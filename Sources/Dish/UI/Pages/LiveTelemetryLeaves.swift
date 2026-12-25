// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Isolated 4 Hz / 1 Hz live telemetry leaf views (D-82): reading
/// `model.telemetryFacts` strictly inside these leaf bodies prevents
/// parent `HomePage` and `ControllersPage` card grids from re-evaluating
/// or recalculating layout while scrolling.
struct LiveTelemetryFooter: View {
    @Environment(AppModel.self) var model
    private let words = L10n.app

    var body: some View {
        let footer = telemetryFooter(model.telemetryFacts, words: words)
        TelemetryFooter(rates: footer.rates, total: footer.total)
    }
}

/// Isolated 4 Hz / 1 Hz rates leaf for `HomeBindingCard`: renders live mono tabular
/// `500 Hz · 250 Hz · 4 ms` or muted `Paused` without re-evaluating the Home grid.
struct BindingRatesLeaf: View {
    @Environment(AppModel.self) var model

    let context: BindingCardLiveRatesContext

    private let words = L10n.app

    var body: some View {
        let rate = bindingCardLiveRates(
            context: context,
            telemetry: model.telemetryFacts,
            hostTelemetry: model.hostTelemetry,
            words: words
        )
        HomeBindingRatesValue(reading: rate)
    }
}

/// Isolated 1 Hz compact telemetry card for `PcDetailPage`: reads `model.hostTelemetry`
/// inside this leaf so 1 Hz RTT / counter ticks never re-evaluate `PcDetailPage`.
struct PcDetailTelemetryLeaf: View {
    @Environment(AppModel.self) var model

    let connectionId: String
    let isMoonlight: Bool

    private let words = L10n.app

    var body: some View {
        let rows = pcDetailLiveTelemetryRows(
            connectionId: connectionId,
            isMoonlight: isMoonlight,
            telemetry: model.hostTelemetry,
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
    @Environment(AppModel.self) var model

    let slotId: String
    let family: PadFamily

    var body: some View {
        Text(controllerCardLinkText(slotId: slotId, family: family, telemetry: model.telemetryFacts))
            .dishFont(.mono)
            .foregroundColor(DishTheme.muted)
    }
}

struct ControllerCardMotionLeaf: View {
    @Environment(AppModel.self) var model

    let slotId: String
    let hasMotion: Bool

    private let words = L10n.app

    var body: some View {
        let motion = controllerCardMotionText(slotId: slotId, hasMotion: hasMotion, telemetry: model.telemetryFacts, words: words)
        if let motion {
            Text(motion)
                .dishFont(.mono, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

struct ControllerCardReportingBorderLeaf: View {
    @Environment(AppModel.self) var model

    let slotId: String

    var body: some View {
        let stroke = controllerCardStrokeColor(slotId: slotId, telemetry: model.telemetryFacts)
        RoundedRectangle(cornerRadius: DishSize.cardRadius)
            .stroke(stroke, lineWidth: DishSize.hairline)
            .animation(.easeOut(duration: 0.2), value: stroke)
            .allowsHitTesting(false)
    }
}

/// Isolated 1 Hz PC-card session/latency/retry leaf: reads `model.hostTelemetry`
/// so RTT jitter never re-evaluates `HomePage`, `ConnectionsPage`, or card grids.
struct PcCardSessionValueLeaf: View {
    @Environment(AppModel.self) var model

    let connectionId: String
    let context: PcCardLiveSessionContext

    private let words = L10n.app

    var body: some View {
        let value = pcCardLiveSessionValue(
            connectionId: connectionId,
            context: context,
            telemetry: model.hostTelemetry,
            words: words
        )
        Text(value)
            .dishFont(.detail, tabular: true)
            .foregroundColor(context.baseTone)
            .lineLimit(1)
            .help(value)
    }
}

/// Isolated 1 Hz streaming-pill leaf: injects per-host latency into `StreamingPill`
/// so `ShellView` never re-evaluates on RTT ticks.
struct LiveStreamingPillLeaf: View {
    @Environment(AppModel.self) var model

    let baseState: StreamingPillState
    let actions: ShellHeader.Actions
    let mic: MicChipState?

    private let words = L10n.app

    var body: some View {
        let enriched = streamingPillWithTelemetry(baseState, telemetry: model.hostTelemetry, words: words)
        StreamingPill(state: enriched, actions: actions, mic: mic)
    }
}

/// Isolated 1 Hz latency/retry suffix for `PcDetailPage`'s overview header.
struct PcDetailLatencyLeaf: View {
    @Environment(AppModel.self) var model

    let connectionId: String
    let live: LinkState

    private let words = L10n.app

    var body: some View {
        let suffix = pcDetailLiveStatusSuffix(connectionId: connectionId, live: live, telemetry: model.hostTelemetry, words: words)
        if let suffix {
            Text(suffix)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

/// Isolated 1 Hz picture telemetry row for `PcDetailPage` (`Screen and sound › Picture`).
struct PcDetailPictureLeaf: View {
    @Environment(AppModel.self) var model

    let label: String

    private let words = L10n.app

    var body: some View {
        let figures = screenPictureFiguresText(model.playWindowFacts.telemetry, words: words)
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

/// Isolated 1 Hz latency label inside `DestinationRow` (`ControllerPage` / `SetupPage`).
struct DestinationLatencyLeaf: View {
    @Environment(AppModel.self) var model

    let connectionId: String
    let showsLatency: Bool

    private let words = L10n.app

    var body: some View {
        let latency = destinationLiveLatency(
            connectionId: connectionId,
            showsLatency: showsLatency,
            telemetry: model.hostTelemetry,
            words: words
        )
        if let latency {
            Text(latency)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
        }
    }
}

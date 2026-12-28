// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Callbacks for the non-sheet Chromecast companion remote popover (D-109).
struct CastCompanionActions {
    let onPullHere: () -> Void
    let onSelectAudio: (CastCompanionAudioChoice) -> Void
    let onSelectOverlayMode: (ScreenCastOverlayMode) -> Void
    let onSwitchApp: (PlaySwitchAppItem) -> Void
    let onStopTvStream: () -> Void
    let onCloseApp: () -> Void
}

/// Live Chromecast companion remote popover anchored to the Home Play card (D-109).
/// Kept outside `UI/Kit/` per `ImportBoundariesTests`.
struct CastCompanionPopover: View {

    let visual: CastCompanionVisual
    let actions: CastCompanionActions

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(visual.title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Text(visual.appName)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                if let controllers = visual.boundControllersText {
                    Text(controllers)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.primary)
                }
            }

            Button(visual.pullHereTitle, action: actions.onPullHere)
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

            audioPicker
            telemetryPicker

            if !visual.switchApps.isEmpty {
                switchAppStrip
            }

            Divider().background(DishTheme.outline)

            HStack(spacing: DishSpace.s3) {
                Button(visual.stopTvStreamTitle, role: .destructive, action: actions.onStopTvStream)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                if let closeTitle = visual.closeAppTitle {
                    Button(closeTitle, role: .destructive, action: actions.onCloseApp)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
        }
        .padding(DishSpace.s5)
        .frame(minWidth: DishSize.overlayWidth)
    }

    private var audioPicker: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(visual.audioLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            Picker(
                visual.audioLabel,
                selection: Binding(
                    get: { visual.audioChoice },
                    set: { actions.onSelectAudio($0) }
                )
            ) {
                ForEach(visual.audioOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var telemetryPicker: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(visual.telemetryLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            Picker(
                visual.telemetryLabel,
                selection: Binding(
                    get: { visual.overlayMode },
                    set: { actions.onSelectOverlayMode($0) }
                )
            ) {
                ForEach(visual.overlayOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var switchAppStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DishSpace.s2) {
                ForEach(visual.switchApps) { item in
                    Button {
                        actions.onSwitchApp(item)
                    } label: {
                        HStack(spacing: DishSpace.s1) {
                            Image(systemName: item.symbolName)
                                .dishFont(.caption)
                            Text(item.name)
                                .dishFont(.caption)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(item.tint)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
                }
            }
        }
    }
}

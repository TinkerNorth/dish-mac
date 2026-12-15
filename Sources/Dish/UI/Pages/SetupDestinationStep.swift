// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Destination: the paired hosts to pick, the satellites and Moonlight hosts
/// a sweep heard with their Pair and inline pairing card, as Connections
/// draws them, the Local Network prompt explained before the first scan, and
/// the way to Satellite when nothing answered.
struct SetupDestinationStepView: View {

    @Environment(AppModel.self) var model
    @Environment(\.openURL) private var openURL
    let step: SetupDestinationStep

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            SetupHeadingView(heading: step.heading)
            if let priming = step.priming {
                PrimingCard(state: priming, prime: model.primeLocalNetwork) {
                    model.openCustomConnection()
                }
            }
            ScanHeader(
                title: step.foundTitle,
                scanTitle: step.scan.title,
                scanEnabled: step.scan.enabled,
                scanning: step.scan.showsBar,
                statusLabel: step.scan.statusLabel,
                scan: model.startScan,
                extra: ScanHeader.Extra(title: step.customConnectionTitle) {
                    model.openCustomConnection()
                }
            )
            ForEach(step.satellites) { row in
                DestinationRow(state: row, pick: model.pickSetupDestination)
            }
            ForEach(step.found) { row in
                FoundRow(state: row)
            }
            if step.showsMoonlightSection {
                SectionHeader(title: step.moonlightTitle)
                ForEach(step.moonlight) { row in
                    DestinationRow(state: row, pick: model.pickSetupDestination)
                }
                ForEach(step.moonlightFound) { row in
                    MoonlightHostRow(state: row)
                }
                if let pin = step.moonlightPin {
                    MoonlightPinCard(
                        state: pin.card,
                        cancel: { model.cancelMoonlightPairing(pin.hostId) },
                        newCode: { model.newMoonlightCode(pin.hostId) }
                    )
                }
            }
            if let looking = step.looking {
                LookingCard(state: looking, custom: { model.openCustomConnection() }, scan: model.startScan)
            }
            if let empty = step.empty {
                NothingFoundCard(state: empty, secondary: model.startScan) {
                    model.openCustomConnection()
                }
            }
            HStack(spacing: DishSpace.s4) {
                Text(step.footnote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Button(action: getApp) {
                    HStack(spacing: DishSpace.s1) {
                        Text(step.getApp.title)
                        Image(systemName: "arrow.up.right.square")
                    }
                }
                .buttonStyle(.link)
                .dishFont(.caption)
            }
        }
    }

    private func getApp() {
        if let url = step.getApp.url {
            openURL(url)
        }
    }
}

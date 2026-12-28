// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Live Page 2 of Welcome: lets screen-only and controller users alike discover,
/// pair, or start playing a PC in <= 2 taps with 0 controllers required (D-102).
struct FastTrackOnboardingView: View {

    let visual: FastTrackOnboardingVisual
    let onPlayPc: (String) -> Void
    let onPairPc: (String) -> Void
    let onOpenSetup: () -> Void
    let onOpenCustomConnection: () -> Void
    let onScanAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            switch visual.step {
            case let .readyToGo(title, primaryAction, secondaryAction, pcId):
                readyCard(
                    title: title,
                    primaryAction: primaryAction,
                    secondaryAction: secondaryAction,
                    pcId: pcId
                )
            case let .findYourPc(title, subtitle, _):
                discoveryCard(title: title, subtitle: subtitle)
            }
        }
        .frame(maxWidth: DishSize.welcomeColumn, alignment: .leading)
    }

    private func readyCard(
        title: String,
        primaryAction: String,
        secondaryAction: String?,
        pcId: String
    ) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Text(title)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
            HStack(spacing: DishSpace.s3) {
                Button {
                    onPlayPc(pcId)
                } label: {
                    Text(primaryAction)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                if let secondary = secondaryAction {
                    Button(secondary, action: onOpenSetup)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
        }
        .padding(DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.primary, lineWidth: DishSize.hairline)
        )
    }

    private func discoveryCard(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            discoveryHeader(title: title, subtitle: subtitle)
            if !visual.discoveredRows.isEmpty {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    ForEach(visual.discoveredRows) { row in
                        discoveredPcRow(row)
                    }
                }
            }
            HStack(spacing: DishSpace.s3) {
                Button(visual.customConnectionTitle, action: onOpenCustomConnection)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(visual.scanAgainTitle, action: onScanAgain)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
        .padding(DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func discoveryHeader(title: String, subtitle: String) -> some View {
        HStack(spacing: DishSpace.s3) {
            if visual.isScanning {
                DishSpinner(size: DishSize.buttonSpinner)
            }
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Text(subtitle)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func discoveredPcRow(_ row: FastTrackDiscoveredPcRow) -> some View {
        HStack(spacing: DishSpace.s3) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(row.name)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                Text(row.detail)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: DishSpace.s2)
            Button(row.actionTitle) {
                onPairPc(row.id)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
        }
        .padding(DishSpace.s3)
        .background(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .fill(DishTheme.surfaceDim)
        )
    }
}

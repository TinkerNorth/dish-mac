// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Per-card Home Play Card trailing header controls (`Play on: …` destination picker
/// pill + live Cast `Remote` companion popover, D-109). Kept outside `UI/Kit/`.
struct HomePlayCardAccessoryView: View {

    let accessory: PlayCardDestinationAccessory
    let buttonsFocusable: Bool
    let onTargetsPollingChanged: (Bool) -> Void
    let onSelectDestination: (String?) -> Void
    let onRefreshDestinations: () -> Void
    let castActions: CastCompanionActions

    @State private var destinationOpen = false
    @State private var remoteOpen = false

    var body: some View {
        HStack(spacing: DishSpace.s1) {
            if let remoteTitle = accessory.castRemoteTitle, let companion = accessory.castCompanion {
                Button {
                    remoteOpen.toggle()
                } label: {
                    Text(remoteTitle)
                        .dishFont(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .controlSize(.small)
                .focusable(buttonsFocusable)
                .popover(isPresented: $remoteOpen, arrowEdge: .bottom) {
                    CastCompanionPopover(visual: companion, actions: castActions)
                }
            }
            Button {
                destinationOpen.toggle()
            } label: {
                HStack(spacing: DishSpace.s1) {
                    Image(systemName: "tv")
                        .dishFont(.caption)
                    Text(accessory.playOnLabel)
                        .dishFont(.caption)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
            .focusable(buttonsFocusable)
            .popover(isPresented: $destinationOpen, arrowEdge: .bottom) {
                PlayDestinationPopover(
                    visual: accessory.destinationVisual,
                    onSelect: { targetId in
                        destinationOpen = false
                        onSelectDestination(targetId)
                    },
                    onRefresh: onRefreshDestinations
                )
            }
        }
        .onChange(of: destinationOpen) { _, open in
            onTargetsPollingChanged(open)
        }
        .onDisappear {
            onTargetsPollingChanged(false)
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Optional Satellite destination pill + live Cast companion popover model (D-109).
struct PlayCardDestinationAccessory: Equatable {
    let playOnLabel: String
    let destinationVisual: PlayDestinationVisual
    let castRemoteTitle: String?
    let castCompanion: CastCompanionVisual?
    let castCurrentAppId: String?
    let castCurrentAppName: String
}

/// Single selectable row inside the unified `PlayDestinationPopover` (D-109).
struct PlayDestinationOption: Equatable, Identifiable {
    let id: String
    let targetId: String?
    let title: String
    let subtitle: String
    let symbolName: String
    let badgeText: String?
    let isSelected: Bool
    let isDisabled: Bool
    let tint: Color?
}

/// Pure view model for the unified `PlayDestinationPopover` shared by Home, PC Detail,
/// and the Play Command Overlay, implementing native Dish TV deduplication (D-109).
struct PlayDestinationVisual: Equatable {
    let title: String
    let thisMacGroupTitle: String
    let thisMacOption: PlayDestinationOption
    let dishOnTvGroupTitle: String
    let dishOnTvOptions: [PlayDestinationOption]
    let chromecastGroupTitle: String
    let chromecastOptions: [PlayDestinationOption]
    let advancedWebCastToggleLabel: String?
    let hiddenWebCastOptions: [PlayDestinationOption]
    let castBlockedNote: String?
    let searchingText: String?
    let emptyTvsText: String?
    let refreshLabel: String
}

/// Active destination label shown on the Home Play card `Play on: …` pill.
func playOnPillLabel(
    snapshot: PcScreenSnapshot?,
    selectedTargetId: String?,
    words: L10n = .app
) -> String {
    if case let .cast(targetId, targetName, _) = snapshot?.state?.video {
        let name = targetName.isEmpty ? targetId : targetName
        return words.playOnDestination(name)
    }
    if let selectedTargetId,
       let target = snapshot?.targets.first(where: { $0.id == selectedTargetId })
    {
        return words.playOnDestination(target.name)
    }
    return words.playOnDestination(words.thisMac)
}

func playDestinationVisual(
    targets: [ScreenTarget],
    selectedTargetId: String?,
    searching: Bool,
    castBlocked: Bool,
    words: L10n = .app
) -> PlayDestinationVisual {
    let thisMacSelected = selectedTargetId == nil
    let thisMac = PlayDestinationOption(
        id: "self",
        targetId: nil,
        title: words.thisMac,
        subtitle: words.playDestinationNativeSubtitle,
        symbolName: "laptopcomputer",
        badgeText: nil,
        isSelected: thisMacSelected,
        isDisabled: false,
        tint: thisMacSelected ? DishTheme.primary : nil
    )
    let grouped = partitionDestinationTargets(
        targets,
        selectedTargetId: selectedTargetId,
        castBlocked: castBlocked,
        words: words
    )
    let advancedLabel = grouped.hiddenWebCast.first.map { words.playDestinationShowWebCast($0.title) }
    let hasAnyTv = !grouped.dishOnTv.isEmpty || !grouped.castOnly.isEmpty
    return PlayDestinationVisual(
        title: words.playDestinationTitle,
        thisMacGroupTitle: words.playDestinationThisMacGroup,
        thisMacOption: thisMac,
        dishOnTvGroupTitle: words.playDestinationDishOnTvGroup,
        dishOnTvOptions: grouped.dishOnTv,
        chromecastGroupTitle: words.playDestinationChromecastGroup,
        chromecastOptions: grouped.castOnly,
        advancedWebCastToggleLabel: advancedLabel,
        hiddenWebCastOptions: grouped.hiddenWebCast,
        castBlockedNote: castBlocked ? words.playDestinationCastBlockedNote : nil,
        searchingText: searching ? words.lookingForTvs : nil,
        emptyTvsText: !searching && !hasAnyTv ? words.noTvsFound : nil,
        refreshLabel: words.playDestinationRefresh
    )
}

private struct PartitionedDestinations {
    var dishOnTv: [PlayDestinationOption] = []
    var castOnly: [PlayDestinationOption] = []
    var hiddenWebCast: [PlayDestinationOption] = []
}

private func partitionDestinationTargets(
    _ targets: [ScreenTarget],
    selectedTargetId: String?,
    castBlocked: Bool,
    words: L10n
) -> PartitionedDestinations {
    var result = PartitionedDestinations()
    for target in targets {
        if let native = target.nativeDish {
            let nativeId = "native:\(native.deviceId)"
            let selected = selectedTargetId == target.id || selectedTargetId == nativeId
            result.dishOnTv.append(PlayDestinationOption(
                id: nativeId,
                targetId: target.id,
                title: native.name.isEmpty ? target.name : native.name,
                subtitle: native.platform.isEmpty ? target.model : native.platform,
                symbolName: "tv.fill",
                badgeText: words.playDestinationNativeBadge,
                isSelected: selected,
                isDisabled: !native.online,
                tint: selected ? DishTheme.primary : nil
            ))
            let webSelected = selectedTargetId == "web:\(target.id)"
            result.hiddenWebCast.append(makeCastOption(
                id: "web:\(target.id)",
                target: target,
                selected: webSelected,
                castBlocked: castBlocked
            ))
        } else {
            let selected = selectedTargetId == target.id
            result.castOnly.append(makeCastOption(
                id: target.id,
                target: target,
                selected: selected,
                castBlocked: castBlocked
            ))
        }
    }
    return result
}

private func makeCastOption(
    id: String,
    target: ScreenTarget,
    selected: Bool,
    castBlocked: Bool
) -> PlayDestinationOption {
    PlayDestinationOption(
        id: id,
        targetId: target.id,
        title: target.name,
        subtitle: target.model,
        symbolName: "tv",
        badgeText: target.capabilityTier,
        isSelected: selected,
        isDisabled: castBlocked,
        tint: selected ? DishTheme.primary : nil
    )
}

func buildPlayDestinationAccessory(
    summary: ConnectionSummary,
    snapshot: PcScreenSnapshot?,
    access: ScreenAccessFacts,
    selectedTargetId: String?,
    words: L10n
) -> PlayCardDestinationAccessory? {
    guard summary.live == .connected, access.screenGranted else { return nil }
    let activeCastTarget: (id: String, name: String)? = if case let .cast(id, name, _) = snapshot?.state?.video {
        (id, name.isEmpty ? id : name)
    } else {
        nil
    }
    let effectiveSelected = activeCastTarget?.id ?? selectedTargetId
    let destinationVisual = playDestinationVisual(
        targets: snapshot?.targets ?? [],
        selectedTargetId: effectiveSelected,
        searching: snapshot?.targetsSearching ?? false,
        castBlocked: snapshot?.castBlocked ?? false,
        words: words
    )
    let companion: CastCompanionVisual? = if let cast = activeCastTarget, let snapshot {
        castCompanionVisual(
            targetName: cast.name,
            snapshot: snapshot,
            boundControllerCount: summary.boundSlotIds.count,
            words: words
        )
    } else {
        nil
    }
    let currentId = snapshot?.state?.app?.id
    let currentName = currentId.flatMap { id in snapshot?.state?.apps.first { $0.id == id }?.name } ?? currentId ?? ""
    return PlayCardDestinationAccessory(
        playOnLabel: playOnPillLabel(snapshot: snapshot, selectedTargetId: selectedTargetId, words: words),
        destinationVisual: destinationVisual,
        castRemoteTitle: companion != nil ? words.castRemoteAction : nil,
        castCompanion: companion,
        castCurrentAppId: currentId,
        castCurrentAppName: currentName
    )
}

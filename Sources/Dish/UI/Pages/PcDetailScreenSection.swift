// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// PC detail `Screen and sound` section (D-91, `detail-screens.md`):
/// Screen access status & hints, full Apps list with Play & polite Close confirmation,
/// `Show on` popover with 2 s Cast target polling, `Sound` route controls, and
/// isolated 1 Hz `Picture` telemetry leaf.
struct PcDetailScreenSection: View {

    let connectionId: String
    let screenState: PcDetailScreenState
    let onPlayApp: (String) -> Void
    let onCloseApp: (String, String) -> Void
    var onForceCloseApp: (String, String) -> Void = { _, _ in }
    var onOpenAppLibrary: () -> Void = {}
    let onShowOff: () -> Void
    let onShowHere: () -> Void
    let onShowCast: (String) -> Void
    let onSoundWithScreen: () -> Void
    let onSoundHere: () -> Void
    let onSoundOff: () -> Void
    let onTargetsPollingChanged: (Bool) -> Void

    @State private var showOnPopover = false
    @State private var pendingClose: PcDetailCloseAppConfirmation?
    @State private var pendingForceClose: PcDetailCloseAppConfirmation?

    private var closeDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingClose != nil },
            set: { presented in
                if !presented {
                    pendingClose = nil
                }
            }
        )
    }

    private var forceCloseDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingForceClose != nil },
            set: { presented in
                if !presented {
                    pendingForceClose = nil
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: screenState.sectionTitle)
            screenRow
            if !screenState.apps.isEmpty {
                Divider().background(DishTheme.outline)
                appsSection
            }
            if !screenState.activeStreams.isEmpty {
                Divider().background(DishTheme.outline)
                activeStreamsSection
            }
            if let showOn = screenState.showOn {
                Divider().background(DishTheme.outline)
                showOnRow(showOn)
            }
            if let sound = screenState.sound {
                Divider().background(DishTheme.outline)
                soundRow(sound)
            }
            if let hostPipeline = screenState.hostPipeline {
                Divider().background(DishTheme.outline)
                hostPipelineRow(hostPipeline)
            }
            if screenState.showsPictureRow {
                Divider().background(DishTheme.outline)
                PcDetailPictureLeaf(label: screenState.pictureLabel)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
        .onChange(of: showOnPopover) { _, open in
            onTargetsPollingChanged(open)
        }
        .onDisappear {
            onTargetsPollingChanged(false)
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingClose),
            isPresented: closeDialogPresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingClose {
                Button(confirm.confirm, role: .destructive) {
                    pendingClose = nil
                    onCloseApp(confirm.appId, confirm.appName)
                }
                Button(confirm.cancel, role: .cancel) {
                    pendingClose = nil
                }
            }
        } message: {
            if let confirm = pendingClose {
                Text(confirm.message)
            }
        }
        .confirmationDialog(
            closeAppDialogTitle(pendingForceClose),
            isPresented: forceCloseDialogPresented,
            titleVisibility: .visible
        ) {
            if let confirm = pendingForceClose {
                Button(confirm.confirm, role: .destructive) {
                    pendingForceClose = nil
                    onForceCloseApp(confirm.appId, confirm.appName)
                }
                Button(confirm.cancel, role: .cancel) {
                    pendingForceClose = nil
                }
            }
        } message: {
            if let confirm = pendingForceClose {
                Text(confirm.message)
            }
        }
    }

    private var screenRow: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            HStack {
                Text(screenState.screenRowLabel)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                Text(screenState.screenRowValue)
                    .dishFont(.body)
                    .foregroundColor(screenState.screenRowTone)
            }
            if let subline = screenState.screenRowSubline {
                Text(subline)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
            }
            if let hint = screenState.screenRowHint {
                Text(hint)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            HStack {
                Text(screenState.appsLabel)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s3)
                Button(screenState.allAppsTitle, action: onOpenAppLibrary)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                ForEach(screenState.apps) { app in
                    appRow(app)
                }
            }
        }
    }

    private func appRow(_ app: PcDetailAppRowState) -> some View {
        HStack(spacing: DishSpace.s4) {
            if app.isSelected {
                RoundedRectangle(cornerRadius: DishSize.playBarRadius, style: .continuous)
                    .fill(DishTheme.primary)
                    .frame(width: DishSize.playSelectedBarHeight, height: DishSize.playSelectedBarWidth)
            }
            AppArtworkImageView(request: app.coverRequest) {
                Image(systemName: app.symbolName)
                    .dishFont(.body)
                    .foregroundColor(app.titleTone)
            }
            .frame(width: DishSize.cardActionButtonDefault, height: DishSize.cardActionButtonDefault)
            .clipShape(RoundedRectangle(cornerRadius: DishSize.posterBadgeRadius, style: .continuous))
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(app.name)
                    .dishFont(.body)
                    .foregroundColor(app.titleTone)
                    .lineLimit(1)
                if let status = app.statusText {
                    Text(status)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
            }
            Spacer(minLength: DishSpace.s3)
            appRowActions(app)
        }
        .padding(.horizontal, DishSpace.s4)
        .padding(.vertical, DishSpace.s3)
        .background(
            RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                .fill(app.rowFill)
        )
        .accessibilityAddTraits(app.isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func appRowActions(_ app: PcDetailAppRowState) -> some View {
        if let forceConfirm = app.forceCloseConfirm {
            Button(app.forceCloseLabel, role: .destructive) {
                pendingForceClose = forceConfirm
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
        } else if app.canClose {
            Button(app.closeLabel) {
                pendingClose = app.closeConfirm
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
        }
        Button(app.playLabel) {
            onPlayApp(app.id)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .controlSize(.small)
        .disabled(!app.canPlay)
    }
}

private extension PcDetailScreenSection {
    func showOnRow(_ showOn: PcDetailShowOnState) -> some View {
        HStack {
            Text(showOn.label)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            Spacer(minLength: DishSpace.s4)
            Button {
                showOnPopover.toggle()
            } label: {
                HStack(spacing: DishSpace.s2) {
                    Text(showOn.currentValueText)
                        .dishFont(.body)
                    Image(systemName: "chevron.up.chevron.down")
                        .dishFont(.caption)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .popover(isPresented: $showOnPopover, arrowEdge: .bottom) {
                showOnPopoverContent(showOn)
            }
        }
    }

    func showOnPopoverContent(_ showOn: PcDetailShowOnState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            showOnOptionRow(
                title: showOn.offLabel,
                selected: showOn.currentChoice == .off
            ) {
                showOnPopover = false
                onShowOff()
            }
            showOnOptionRow(
                title: showOn.thisMacLabel,
                selected: showOn.currentChoice == .thisMac
            ) {
                showOnPopover = false
                onShowHere()
            }
            if showOn.currentChoice == .onAnotherDevice {
                HStack(spacing: DishSpace.s3) {
                    Image(systemName: "checkmark")
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.primary)
                    Text(showOn.onAnotherDeviceLabel)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.muted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DishSpace.s4)
                .padding(.vertical, DishSpace.s2)
            }
            Divider().background(DishTheme.outline)
            showOnTargetsList(showOn)
        }
        .padding(DishSpace.s4)
        .frame(minWidth: DishSize.railExpanded)
    }

    @ViewBuilder
    func showOnTargetsList(_ showOn: PcDetailShowOnState) -> some View {
        if !showOn.targets.isEmpty {
            ForEach(showOn.targets, id: \.id) { target in
                showOnOptionRow(
                    title: target.name,
                    selected: showOn.currentChoice == .cast(id: target.id, name: target.name)
                ) {
                    showOnPopover = false
                    onShowCast(target.id)
                }
            }
        }
        if let status = showOn.targetsStatusText {
            Text(status)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .padding(.horizontal, DishSpace.s4)
                .padding(.vertical, DishSpace.s2)
        }
    }

    func showOnOptionRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s3) {
                Image(systemName: "checkmark")
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.primary)
                    .opacity(selected ? 1 : 0)
                Text(title)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DishSpace.s4)
            .padding(.vertical, DishSpace.s2)
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.tileRadius))
    }

    func soundRow(_ sound: PcDetailSoundState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            HStack {
                Text(sound.label)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                if sound.isSupported {
                    Menu {
                        if sound.showsWithScreen {
                            Button(sound.withScreenLabel, action: onSoundWithScreen)
                        }
                        if sound.showsThisMac {
                            Button(sound.thisMacLabel, action: onSoundHere)
                        }
                        if sound.showsOff {
                            Button(sound.offLabel, action: onSoundOff)
                        }
                        if sound.currentChoice == .onAnotherDevice {
                            Button(sound.onAnotherDeviceLabel) {}
                                .disabled(true)
                        }
                    } label: {
                        Text(sound.currentValueText)
                            .dishFont(.body)
                    }
                    .menuStyle(.borderedButton)
                } else {
                    Text(sound.unsupportedText)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.muted)
                }
            }
            if !sound.isSupported {
                Text(sound.unsupportedHint)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
    }

    func hostPipelineRow(_ pipeline: PcDetailHostPipelineState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            HStack {
                Text(pipeline.label)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                Text(pipeline.value)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
            }
            if let note = pipeline.softwareEncodingNote {
                Text(note)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
    }

    var activeStreamsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(screenState.activeStreamsTitle)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            ForEach(screenState.activeStreams) { stream in
                HStack(spacing: DishSpace.s3) {
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(stream.deviceName)
                            .dishFont(.body)
                            .foregroundColor(DishTheme.onSurface)
                        Text(stream.detailLine)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                    }
                    Spacer(minLength: DishSpace.s2)
                    Text(stream.policyLabel)
                        .dishFont(.caption)
                        .foregroundColor(stream.policyTone)
                }
            }
        }
    }
}

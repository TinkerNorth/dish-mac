// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Bottom-bar command controls and anchored popovers for `PlayCommandOverlayView`
/// (MAC-P0-3: every popover shares `activePopover` / `popoverBinding`).
extension PlayCommandOverlayView {
    var resumeButton: some View {
        Button(action: actions.onResume) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "play.fill")
                    .dishFont(.detail)
                Text(state.resumeTitle)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onPrimary)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(DishTheme.primary)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    var leaveStreamButton: some View {
        Button(action: actions.onLeaveStream) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .dishFont(.detail)
                Text(state.leaveStreamTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .help(state.leaveStreamHelp)
    }

    @ViewBuilder
    var closeOrForceCloseButton: some View {
        if state.canForceClose {
            Button(state.forceCloseTitle, role: .destructive, action: actions.onForceClose)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        } else if state.canCloseApp {
            Button(state.closeAppTitle, role: .destructive, action: actions.onCloseApp)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
    }

    var inputModeButton: some View {
        Button(action: actions.onToggleInputMode) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.inputModeSymbolName)
                    .dishFont(.detail)
                Text(state.inputModeLabel)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    var pointerLockButton: some View {
        Button(action: actions.onTogglePointerLock) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "cursorarrow.click.2")
                    .dishFont(.detail)
                Text(state.pointerLockTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    var specialKeysButton: some View {
        Button {
            togglePopover(.specialKeys)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "command")
                    .dishFont(.detail)
                Text(state.specialKeysTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.specialKeys), arrowEdge: .top) {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                specialKeyRow(state.winCmdTitle, chord: .metaKey)
                specialKeyRow(state.altTabTitle, chord: .altTab)
                specialKeyRow(state.ctrlAltDelTitle, chord: .ctrlAltDel)
                specialKeyRow(state.escTitle, chord: .escape)
            }
            .padding(DishSpace.s4)
            .preferredColorScheme(.dark)
        }
    }

    func specialKeyRow(_ title: String, chord: SpecialKeyChord) -> some View {
        Button(title) {
            closeActivePopover()
            actions.onSendSpecialKey(chord)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }

    var virtualKeyboardButton: some View {
        Button {
            togglePopover(.virtualKeyboard)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "keyboard")
                    .dishFont(.detail)
                Text(state.virtualKeyboardTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.virtualKeyboard), arrowEdge: .top) {
            PlayVirtualKeyboardPopover(
                onSendKey: actions.onSendVirtualKey,
                onSendSpecialChord: actions.onSendSpecialKey
            )
            .preferredColorScheme(.dark)
        }
    }

    var clipboardButton: some View {
        Button {
            togglePopover(.clipboard)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "doc.on.clipboard")
                    .dishFont(.detail)
                Text(state.clipboardTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.clipboard), arrowEdge: .top) {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Button(state.sendClipboardTitle) {
                    closeActivePopover()
                    actions.onSendClipboard()
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                Toggle(
                    state.clipboardSyncLabel,
                    isOn: Binding(
                        get: { state.clipboardSyncEnabled },
                        set: { actions.onToggleClipboardSync($0) }
                    )
                )
            }
            .padding(DishSpace.s5)
            .frame(minWidth: DishSize.railExpanded)
            .preferredColorScheme(.dark)
        }
    }

    var videoStreamButton: some View {
        Button {
            togglePopover(.videoStream)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "slider.horizontal.3")
                    .dishFont(.detail)
                Text(state.quickSettingsTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.videoStream), arrowEdge: .top) {
            ScrollView {
                StreamQuickSettingsForm(
                    visual: state.quickSettings,
                    onChange: actions.onChangeQuickSettings,
                    onReset: actions.onResetQuickSettings,
                    onSaveForGame: actions.onSaveForGame,
                    onSaveForPc: actions.onSaveForPc
                )
                .padding(DishSpace.s5)
            }
            .frame(minWidth: DishSize.overlayWidth, maxHeight: DishSize.sheetMaxWidth)
            .preferredColorScheme(.dark)
        }
    }

    func moveScreenButton(_ title: String) -> some View {
        Button {
            togglePopover(.destination)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "tv")
                    .dishFont(.detail)
                Text(title)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.destination), arrowEdge: .top) {
            PlayDestinationPopover(
                visual: state.destinationVisual,
                onSelect: { targetId in
                    closeActivePopover()
                    actions.onSelectDestination(targetId)
                },
                onRefresh: actions.onRefreshDestinations
            )
            .preferredColorScheme(.dark)
        }
    }

    func viewersButton(_ title: String) -> some View {
        Button {
            togglePopover(.roster)
        } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "person.2")
                    .dishFont(.detail)
                Text(title)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .popover(isPresented: popoverBinding(.roster), arrowEdge: .top) {
            MultiStreamRosterPopover(
                visual: state.rosterVisual,
                onSetInputPolicy: actions.onSetViewerInputPolicy,
                onRemoveViewer: actions.onRemoveViewer,
                onTogglePanicMute: actions.onTogglePanicMute
            )
            .preferredColorScheme(.dark)
        }
    }

    var soundButton: some View {
        Button(action: handleSoundButtonTap) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.soundAction.symbolName)
                    .dishFont(.detail)
                Text(state.soundAction.title)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .disabled(!state.soundAction.isEnabled)
        .accessibilityHint(state.soundAction.accessibilityHint)
        .popover(isPresented: popoverBinding(.audioStream), arrowEdge: .top) {
            PlayAudioStreamPopover(visual: state.audioStream, actions: actions.audioStreamActions)
                .preferredColorScheme(.dark)
        }
    }

    private func handleSoundButtonTap() {
        if state.soundAction.intent == .audioStream {
            togglePopover(.audioStream)
        } else {
            actions.onSound()
        }
    }

    var fullScreenButton: some View {
        Button(action: actions.onToggleFullScreen) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: state.fullScreenSymbolName)
                    .dishFont(.detail)
                Text(state.fullScreenTitle)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }
}

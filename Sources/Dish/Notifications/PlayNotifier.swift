// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishEngine
import Foundation

/// Translates Protocol 6 background sound-ended notices and D-91 auto-bind
/// notices into tier-4 `DishNotificationCenter` toasts.
@MainActor
final class PlayNotifier {
    private var cancellables = Set<AnyCancellable>()
    private var playEventCancellables = Set<AnyCancellable>()

    func bind(
        soundEnded: AnyPublisher<SoundEndedMessage, Never>,
        autoBound: AnyPublisher<PlayAutoBindNotice, Never>,
        undoAutoBind: @escaping @MainActor ([String]) -> Void,
        center: DishNotificationCenter,
        words: L10n = .app
    ) {
        cancellables.removeAll()
        soundEnded
            .sink { message in
                let title = soundEndedToastTitle(message, words: words)
                center.info(title: title, key: "screen.soundEnded")
            }
            .store(in: &cancellables)
        autoBound
            .sink { notice in
                let title = autoBindToastTitle(notice, words: words)
                let slotIds = notice.slotIds
                center.info(
                    title: title,
                    action: DishNotification.Action(label: words.undo) {
                        undoAutoBind(slotIds)
                    },
                    key: "play.autoBind"
                )
            }
            .store(in: &cancellables)
    }

    func bindPlayEvents(
        castTargetGone: AnyPublisher<CastTargetGoneNotice, Never>,
        overlayToggle: AnyPublisher<Void, Never>,
        onToggleOverlay: @escaping @MainActor () -> Void,
        virtualKeyboardToggle: AnyPublisher<Void, Never>,
        onToggleVirtualKeyboard: @escaping @MainActor () -> Void,
        center: DishNotificationCenter,
        words: L10n = .app
    ) {
        playEventCancellables.removeAll()
        castTargetGone
            .sink { notice in
                center.info(
                    title: castTargetGoneToastTitle(notice, words: words),
                    key: "cast.targetGone.\(notice.targetId)"
                )
            }
            .store(in: &playEventCancellables)
        overlayToggle
            .sink { onToggleOverlay() }
            .store(in: &playEventCancellables)
        virtualKeyboardToggle
            .sink { onToggleVirtualKeyboard() }
            .store(in: &playEventCancellables)
    }
}

func castTargetGoneToastTitle(_ notice: CastTargetGoneNotice, words: L10n = .app) -> String {
    words.castTargetNoLongerAvailable(notice.targetName)
}

func soundEndedToastTitle(_ message: SoundEndedMessage, words: L10n = .app) -> String {
    switch message {
    case .anotherDeviceTookSound: words.anotherDeviceTookTheSound
    case .couldntPlaySound: words.couldntPlayTheSound
    case .soundConnectionLost: words.soundConnectionLost
    case .soundStopped: words.soundStopped
    }
}

func autoBindToastTitle(_ notice: PlayAutoBindNotice, words: L10n = .app) -> String {
    if notice.controllerNames.count == 1, let single = notice.controllerNames.first {
        return words.controllerBoundToPc(single, notice.pcName)
    }
    return words.controllersBoundToPc(notice.controllerNames.count, notice.pcName)
}

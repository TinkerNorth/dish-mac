// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import GameController

/// An Xbox Elite's back paddles, read with the pad's report into the
/// protocol 4 extended-buttons word.
extension GameControllerInput {

    /// A pad's paddles and their bits, found once at attach so a report walks
    /// a fixed array and builds nothing.
    typealias PaddleInputs = [(input: GCControllerButtonInput, bit: UInt32)]

    /// The paddles an Xbox profile names, all four or none (P1–P4 mapped as
    /// SDL3's Apple backend `SDL_mfijoystick.m` maps them).
    static func paddleInputs(_ pad: GCExtendedGamepad) -> PaddleInputs {
        guard let xbox = pad as? GCXboxGamepad else { return [] }
        let pairs: [(GCControllerButtonInput?, UInt32)] = [
            (xbox.paddleButton1, ProtocolConstants.extButtonRightPaddle1),
            (xbox.paddleButton2, ProtocolConstants.extButtonRightPaddle2),
            (xbox.paddleButton3, ProtocolConstants.extButtonLeftPaddle1),
            (xbox.paddleButton4, ProtocolConstants.extButtonLeftPaddle2)
        ]
        let named = pairs.compactMap { paddle, bit in paddle.map { (input: $0, bit: bit) } }
        return named.count == pairs.count ? named : []
    }

    /// The paddles held, as the extended-buttons word.
    nonisolated static func heldPaddles(_ paddles: PaddleInputs) -> UInt32 {
        paddles.reduce(0) { word, paddle in paddle.input.isPressed ? word | paddle.bit : word }
    }
}

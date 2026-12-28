// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import SwiftUI

/// Visual model for one sticky modifier toggle inside the Virtual Keyboard popover.
struct VirtualKeyboardModifierItem: Equatable, Identifiable {
    let id: String
    let label: String
    let mask: HidModifierMask
    let isActive: Bool
    let tint: Color?
}

/// Pure view model for the compact on-screen Virtual Keyboard popover (D-99 / M-10).
struct PlayVirtualKeyboardVisual: Equatable {
    let title: String
    let modeToggleLabel: String
    let showingFunctionKeys: Bool
    let modifiers: [VirtualKeyboardModifierItem]
    let quickActions: [VirtualKeyboardKey]
    let rows: [[VirtualKeyboardKey]]
    let bottomRow: [VirtualKeyboardKey]
    let altTabLabel: String
}

func playVirtualKeyboardVisual(
    activeModifiers: HidModifierMask,
    showingFunctionKeys: Bool,
    words: L10n = .app
) -> PlayVirtualKeyboardVisual {
    let modifiers = buildModifierItems(activeModifiers: activeModifiers, words: words)
    let quickActions = [
        VirtualKeyboardKey(id: "esc", label: words.escKey, hidUsage: 0x29),
        VirtualKeyboardKey(id: "tab", label: words.virtualKeyboardTab, hidUsage: 0x2B),
        VirtualKeyboardKey(id: "del", label: words.virtualKeyboardDelete, hidUsage: 0x4C)
    ]
    let rows = showingFunctionKeys ? functionKeyRows() : qwertyRows()
    let bottomRow = [
        VirtualKeyboardKey(id: "backspace", label: "⌫", hidUsage: 0x2A),
        VirtualKeyboardKey(id: "space", label: words.virtualKeyboardSpace, hidUsage: 0x2C, isWide: true),
        VirtualKeyboardKey(id: "return", label: words.virtualKeyboardReturn, hidUsage: 0x28),
        VirtualKeyboardKey(id: "left", label: "←", hidUsage: 0x50),
        VirtualKeyboardKey(id: "down", label: "↓", hidUsage: 0x51),
        VirtualKeyboardKey(id: "up", label: "↑", hidUsage: 0x52),
        VirtualKeyboardKey(id: "right", label: "→", hidUsage: 0x4F)
    ]
    return PlayVirtualKeyboardVisual(
        title: words.virtualKeyboardTitle,
        modeToggleLabel: showingFunctionKeys ? words.virtualKeyboardLetters : words.virtualKeyboardFnKeys,
        showingFunctionKeys: showingFunctionKeys,
        modifiers: modifiers,
        quickActions: quickActions,
        rows: rows,
        bottomRow: bottomRow,
        altTabLabel: words.altTabKey
    )
}

private func buildModifierItems(activeModifiers: HidModifierMask, words: L10n) -> [VirtualKeyboardModifierItem] {
    let defs: [(String, String, HidModifierMask)] = [
        ("ctrl", "Ctrl", .leftControl),
        ("alt", "Alt", .leftAlt),
        ("shift", "Shift", .leftShift),
        ("meta", words.winCmdKey, .leftMeta)
    ]
    return defs.map { id, label, mask in
        let active = activeModifiers.contains(mask)
        return VirtualKeyboardModifierItem(
            id: id,
            label: label,
            mask: mask,
            isActive: active,
            tint: active ? DishTheme.primary : nil
        )
    }
}

private func qwertyRows() -> [[VirtualKeyboardKey]] {
    let row0: [(String, UInt16)] = [
        ("1", 0x1E), ("2", 0x1F), ("3", 0x20), ("4", 0x21), ("5", 0x22),
        ("6", 0x23), ("7", 0x24), ("8", 0x25), ("9", 0x26), ("0", 0x27)
    ]
    let row1: [(String, UInt16)] = [
        ("Q", 0x14), ("W", 0x1A), ("E", 0x08), ("R", 0x15), ("T", 0x17),
        ("Y", 0x1C), ("U", 0x18), ("I", 0x0C), ("O", 0x12), ("P", 0x13)
    ]
    let row2: [(String, UInt16)] = [
        ("A", 0x04), ("S", 0x16), ("D", 0x07), ("F", 0x09), ("G", 0x0A),
        ("H", 0x0B), ("J", 0x0D), ("K", 0x0E), ("L", 0x0F), ("-", 0x2D)
    ]
    let row3: [(String, UInt16)] = [
        ("Z", 0x1D), ("X", 0x1B), ("C", 0x06), ("V", 0x19), ("B", 0x05),
        ("N", 0x11), ("M", 0x10), (",", 0x36), (".", 0x37), ("/", 0x38)
    ]
    return [row0, row1, row2, row3].map { row in
        row.map { VirtualKeyboardKey(id: "k_\($0.0)", label: $0.0, hidUsage: $0.1) }
    }
}

private func functionKeyRows() -> [[VirtualKeyboardKey]] {
    let row1: [(String, UInt16)] = [
        ("F1", 0x3A), ("F2", 0x3B), ("F3", 0x3C), ("F4", 0x3D), ("F5", 0x3E), ("F6", 0x3F)
    ]
    let row2: [(String, UInt16)] = [
        ("F7", 0x40), ("F8", 0x41), ("F9", 0x42), ("F10", 0x43), ("F11", 0x44), ("F12", 0x45)
    ]
    return [row1, row2].map { row in
        row.map { VirtualKeyboardKey(id: "fn_\($0.0)", label: $0.0, hidUsage: $0.1) }
    }
}

func virtualKeyboardKeyMinWidth(isWide: Bool) -> CGFloat {
    isWide ? DishSize.cardLabelColDefault : DishSize.cardActionButtonDefault
}

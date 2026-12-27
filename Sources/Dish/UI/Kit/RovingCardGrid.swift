// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Content-Space Grid Law (D-80 Law 1): derives desktop card column count strictly from
/// measured available canvas width (`floor((availableWidth + cardGap) / (cardWidth + cardGap))`).
func desktopCardGridColumns(
    availableWidth: CGFloat,
    cardWidth: CGFloat = DishSize.desktopCardWidth,
    cardGap: CGFloat = DishSpace.cardGap
) -> Int {
    let unit = cardWidth + cardGap
    guard unit > 0 else { return 1 }
    return max(1, Int(floor((availableWidth + cardGap) / unit)))
}

private func makeDesktopCardColumns(_ count: Int, adaptiveRange: ClosedRange<CGFloat>?) -> [GridItem] {
    let size: GridItem.Size = if let range = adaptiveRange {
        .flexible(minimum: range.lowerBound, maximum: range.upperBound)
    } else {
        .fixed(DishSize.desktopCardWidth)
    }
    return Array(
        repeating: GridItem(size, spacing: DishSpace.cardGap, alignment: .top),
        count: max(1, count)
    )
}

/// Pure arrow-key navigation across a desktop card grid (D-51):
/// Left/Right move linearly across rows (mirrored in RTL); Up/Down move
/// within the same column or land on the last card when the bottom row is
/// shorter. Never wraps.
func rovingNextIndex(
    current: Int,
    direction: MoveCommandDirection,
    count: Int,
    columns: Int,
    isRTL: Bool = false
) -> Int {
    guard count > 0, current >= 0, current < count else { return 0 }
    let cols = max(1, columns)
    switch direction {
    case .right:
        let delta = isRTL ? -1 : 1
        return min(max(current + delta, 0), count - 1)
    case .left:
        let delta = isRTL ? 1 : -1
        return min(max(current + delta, 0), count - 1)
    case .down:
        let next = current + cols
        if next < count {
            return next
        }
        let currentRow = current / cols
        let lastRow = (count - 1) / cols
        return currentRow < lastRow ? count - 1 : current
    case .up:
        let prev = current - cols
        return prev >= 0 ? prev : current
    @unknown default:
        return current
    }
}

/// Pure type-select matcher for a roving card set (D-51): finds the first
/// card whose name starts with `prefix` (case-insensitive).
func rovingTypeSelectIndex(prefix: String, names: [String]) -> Int? {
    let folded = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !folded.isEmpty else { return nil }
    return names.firstIndex { $0.localizedCaseInsensitiveHasPrefix(folded) }
}

private extension String {
    func localizedCaseInsensitiveHasPrefix(_ prefix: String) -> Bool {
        range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Single-Tab-stop roving-focus grid for 340 pt Mac cards (D-40, D-51, D-52).
/// Only the current card is focusable; arrow keys move within the set; Return
/// or Space opens the current card; typing selects by name prefix; VoiceOver
/// exposes a named rotor synced with the current card.
struct RovingCardGrid<Item: Identifiable, CardContent: View>: View where Item.ID: Hashable {

    let items: [Item]
    let rotorTitle: String
    let itemName: (Item) -> String
    let rotorLabel: (Item) -> String
    let adaptiveRange: ClosedRange<CGFloat>?
    let onOpen: (Item) -> Void
    let onFocusChange: (Item.ID?) -> Void
    @ViewBuilder let card: (Item, Bool) -> CardContent

    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedId: Item.ID?
    @AccessibilityFocusState private var voFocusedId: Item.ID?
    @State private var currentId: Item.ID?
    @State private var typeBuffer = ""
    @State private var gridColumns = 2
    @State private var columns: [GridItem]

    init(
        items: [Item],
        rotorTitle: String,
        itemName: @escaping (Item) -> String,
        rotorLabel: @escaping (Item) -> String,
        adaptiveRange: ClosedRange<CGFloat>? = nil,
        onOpen: @escaping (Item) -> Void,
        onFocusChange: @escaping (Item.ID?) -> Void,
        @ViewBuilder card: @escaping (Item, Bool) -> CardContent
    ) {
        self.items = items
        self.rotorTitle = rotorTitle
        self.itemName = itemName
        self.rotorLabel = rotorLabel
        self.adaptiveRange = adaptiveRange
        self.onOpen = onOpen
        self.onFocusChange = onFocusChange
        self.card = card
        _columns = State(initialValue: makeDesktopCardColumns(2, adaptiveRange: adaptiveRange))
    }

    private var effectiveCurrentId: Item.ID? {
        if let currentId, items.contains(where: { $0.id == currentId }) {
            return currentId
        }
        return items.first?.id
    }

    var body: some View {
        let activeId = effectiveCurrentId
        LazyVGrid(columns: columns, alignment: .leading, spacing: DishSpace.cardGap) {
            ForEach(items) { item in
                let isCurrent = item.id == activeId
                card(item, isCurrent)
                    .focusable(isCurrent, interactions: .automatic)
                    .focused($focusedId, equals: item.id)
                    .accessibilityFocused($voFocusedId, equals: item.id)
                    .contentShape(.focusEffect, .rect(cornerRadius: DishSize.cardRadius, style: .continuous))
            }
        }
        .onMeasuredWidthChange { width in
            updateColumns(for: width)
        }
        .onMoveCommand(perform: handleMove)
        .onKeyPress(keys: [.return, .space]) { _ in
            guard let id = effectiveCurrentId, let item = items.first(where: { $0.id == id }) else { return .ignored }
            onOpen(item)
            return .handled
        }
        .onKeyPress(characters: .alphanumerics) { press in
            handleTypeSelect(press.characters)
        }
        .onChange(of: focusedId) { _, newId in
            if let newId {
                currentId = newId
            }
            onFocusChange(newId)
        }
        .onChange(of: voFocusedId) { _, newId in
            if let newId {
                currentId = newId
                onFocusChange(newId)
            }
        }
        .onChange(of: ItemIDList(items: items)) { _, _ in
            reconcileCurrent()
        }
        .accessibilityRotor(rotorTitle) {
            ForEach(items) { item in
                AccessibilityRotorEntry(rotorLabel(item), id: item.id) {
                    currentId = item.id
                    voFocusedId = item.id
                    onFocusChange(item.id)
                }
            }
        }
    }

    private func updateColumns(for width: CGFloat) {
        let unitWidth = adaptiveRange?.lowerBound ?? DishSize.desktopCardWidth
        let count = desktopCardGridColumns(availableWidth: width, cardWidth: unitWidth)
        if count != gridColumns {
            gridColumns = count
            columns = makeDesktopCardColumns(count, adaptiveRange: adaptiveRange)
        }
    }

    private func handleMove(_ direction: MoveCommandDirection) {
        guard let current = effectiveCurrentId,
              let index = items.firstIndex(where: { $0.id == current }) else { return }
        typeBuffer = ""
        let nextIndex = rovingNextIndex(
            current: index,
            direction: direction,
            count: items.count,
            columns: gridColumns,
            isRTL: layoutDirection == .rightToLeft
        )
        let nextId = items[nextIndex].id
        currentId = nextId
        focusedId = nextId
    }

    private func handleTypeSelect(_ chars: String) -> KeyPress.Result {
        guard !chars.isEmpty else { return .ignored }
        let names = items.map(itemName)
        let candidate = typeBuffer + chars
        if let idx = rovingTypeSelectIndex(prefix: candidate, names: names) {
            typeBuffer = candidate
            let id = items[idx].id
            currentId = id
            focusedId = id
            return .handled
        }
        if let idx = rovingTypeSelectIndex(prefix: chars, names: names) {
            typeBuffer = chars
            let id = items[idx].id
            currentId = id
            focusedId = id
            return .handled
        }
        typeBuffer = ""
        return .ignored
    }

    private func reconcileCurrent() {
        guard !items.isEmpty else {
            currentId = nil
            if focusedId != nil {
                focusedId = nil
                onFocusChange(nil)
            }
            return
        }
        if let currentId, items.contains(where: { $0.id == currentId }) {
            return
        }
        let fallback = items.first?.id
        currentId = fallback
        if focusedId != nil {
            focusedId = fallback
        }
    }
}

/// Zero-allocation `Equatable` identity view over `[Item]` for `.onChange(of:)`
/// so body re-evaluations never allocate a fresh `[Item.ID]` array.
private struct ItemIDList<Item: Identifiable>: Equatable {
    let items: [Item]

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.items.count == rhs.items.count else { return false }
        let sameStorage = lhs.items.withUnsafeBufferPointer { left in
            rhs.items.withUnsafeBufferPointer { right in
                left.baseAddress == right.baseAddress
            }
        }
        if sameStorage {
            return true
        }
        return zip(lhs.items, rhs.items).allSatisfy { $0.id == $1.id }
    }
}

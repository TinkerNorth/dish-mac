// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Binding editor (D-70, M-2 draft): edits only Destination + Emulate as,
/// surfaces D-5 per-PC memory note, shows persistent ErrorBanner on failure,
/// and applies in-page ApplyOverlay.
final class BindingEditorMappersTests: XCTestCase {

    private func pc(_ id: String, name: String, maxControllers: Int = 16) -> ConnectionSummary {
        ConnectionSummary(id: id, name: name, address: "192.0.2.10", live: .connected, boundSlotId: nil, maxControllers: maxControllers)
    }

    func testMissingSlotShowsEmptyState() {
        let state = bindingEditorPageState(
            BindingEditorInputs(
                slotId: "gone",
                slots: [],
                connections: [],
                facts: BindingPageFacts(),
                micPermitted: true
            ),
            words: .app
        )
        XCTAssertEqual(state.content, .missing(title: L10n.app.controllerDisconnected, body: L10n.app.plugItBackInToConfigure))
        XCTAssertNil(state.errorBanner)
    }

    func testEditingShowsDestinationEmulatePerPcMemoryAndTwelveMatrixRows() {
        let offered = [
            PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: ""),
            PickableType(id: 1, slug: "ds4", name: "DualShock 4", shortName: "DS4", description: ""),
            PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        ]
        let pad = ControllerSlot(
            id: "pad-1",
            name: "DualSense",
            emulation: SlotEmulation(type: 2, isOverride: false, offered: offered),
            family: .dualSense
        )
        let desk = pc("desk", name: "Desk PC")
        var draft = BindingDraft(slotId: "pad-1", original: BindingChoice())
        draft = reduce(draft, .chooseDestination("desk"))
        draft = reduce(draft, .chooseType(2))
        var facts = BindingPageFacts()
        facts.binding.draft = draft
        facts.binding.candidate = pad
        facts.binding.progress = .idle

        let state = bindingEditorPageState(
            BindingEditorInputs(slotId: "pad-1", slots: [pad], connections: [desk], facts: facts, micPermitted: true),
            words: .app
        )
        guard case let .editing(editor) = state.content else {
            return XCTFail("expected editing state, got \(state.content)")
        }
        XCTAssertEqual(editor.controllerName, "DualSense")
        XCTAssertEqual(editor.perPcMemoryNote, L10n.app.lastUsedOn("Desk PC"))
        XCTAssertEqual(editor.matrix.count, 12)
        XCTAssertTrue(editor.bar.applyEnabled)
    }

    func testApplyFailureProducesPersistentErrorBanner() {
        let pad = ControllerSlot(id: "pad-1", name: "DualSense", family: .dualSense)
        let desk = pc("desk", name: "Desk PC")
        var draft = BindingDraft(slotId: "pad-1", original: BindingChoice())
        draft = reduce(draft, .chooseDestination("desk"))
        var facts = BindingPageFacts()
        facts.binding.draft = draft
        facts.binding.candidate = pad
        facts.binding.progress = .failed(.hostUnreachable)

        let state = bindingEditorPageState(
            BindingEditorInputs(slotId: "pad-1", slots: [pad], connections: [desk], facts: facts, micPermitted: true),
            words: .app
        )
        XCTAssertEqual(state.errorBanner, L10n.app.pcIsBusy)
    }
}

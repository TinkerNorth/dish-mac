// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import Dish

/// Applying binding overlay mapper (`D-84.1`): Cancel remains enabled across
/// every in-flight step (`.running(.binding)` and `.running(.applyingOnHost)`),
/// while ended states expose Close/Done with Cancel hidden.
final class BindingOverlayMappersTests: XCTestCase {

    func testIdleReturnsNoOverlay() {
        XCTAssertNil(applyOverlay(.idle, pad: "DualSense", host: "Den"))
    }

    func testInFlightStepsAlwaysExposeEnabledCancel() throws {
        let binding = try XCTUnwrap(applyOverlay(.running(.binding), pad: "DualSense", host: "Den"))
        XCTAssertEqual(binding.steps.map(\.phase), [.active, .pending])
        XCTAssertEqual(binding.cancel, "Cancel")
        XCTAssertNil(binding.close)
        XCTAssertNil(binding.result)

        let onHost = try XCTUnwrap(applyOverlay(.running(.applyingOnHost), pad: "DualSense", host: "Den"))
        XCTAssertEqual(onHost.steps.map(\.phase), [.done, .active])
        XCTAssertEqual(onHost.cancel, "Cancel", "D-84.1: Cancel must stay available during host confirmation")
        XCTAssertNil(onHost.close)
        XCTAssertNil(onHost.result)
    }

    func testEndedStatesHideCancelAndExposeCloseOrDone() throws {
        let done = try XCTUnwrap(applyOverlay(.done, pad: "DualSense", host: "Den"))
        XCTAssertEqual(done.steps.map(\.phase), [.done, .done])
        XCTAssertNil(done.cancel)
        XCTAssertEqual(done.close, "Done")
        XCTAssertEqual(done.result?.color, DishTheme.success)

        let cancelled = try XCTUnwrap(applyOverlay(.failed(.cancelled), pad: "DualSense", host: "Den"))
        XCTAssertEqual(cancelled.steps.map(\.phase), [.failed, .pending])
        XCTAssertNil(cancelled.cancel)
        XCTAssertEqual(cancelled.close, "Close")
        XCTAssertEqual(cancelled.result, ApplyResultLine(text: "Apply cancelled. Nothing was changed.", color: DishTheme.error))

        let rejected = try XCTUnwrap(applyOverlay(.failed(.rejected), pad: "DualSense", host: "Den"))
        XCTAssertEqual(rejected.steps.map(\.phase), [.done, .failed])
        XCTAssertNil(rejected.cancel)
        XCTAssertEqual(rejected.close, "Close")

        let unreachable = try XCTUnwrap(applyOverlay(.failed(.hostUnreachable), pad: "DualSense", host: "Den"))
        XCTAssertEqual(unreachable.steps.map(\.phase), [.done, .failed])
        XCTAssertNil(unreachable.cancel)
        XCTAssertEqual(unreachable.close, "Close")

        let padGone = try XCTUnwrap(applyOverlay(.failed(.padGone), pad: "DualSense", host: "Den"))
        XCTAssertEqual(padGone.steps.map(\.phase), [.failed, .pending])
        XCTAssertNil(padGone.cancel)
        XCTAssertEqual(padGone.close, "Close")
    }

    func testApplyFeedbackOutcomeMapsSuccessErrorAndSilenceCleanly() {
        XCTAssertEqual(applyFeedbackOutcome(.idle), .none)
        XCTAssertEqual(applyFeedbackOutcome(.running(.binding)), .none)
        XCTAssertEqual(applyFeedbackOutcome(.failed(.cancelled)), .none)
        XCTAssertEqual(applyFeedbackOutcome(.done), .succeeded)
        XCTAssertEqual(applyFeedbackOutcome(.failed(.rejected)), .failed)
        XCTAssertEqual(applyFeedbackOutcome(.failed(.hostUnreachable)), .failed)
        XCTAssertNil(sensoryFeedbackForApply(.none))
        XCTAssertEqual(sensoryFeedbackForApply(.succeeded), .success)
        XCTAssertEqual(sensoryFeedbackForApply(.failed), .error)
    }
}

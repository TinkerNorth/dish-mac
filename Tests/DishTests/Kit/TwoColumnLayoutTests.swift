// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI
import XCTest
@testable import Dish

/// Verifies D-80 2D adaptive layout, desktop window floors, monotonic rail collapse,
/// content-width 2-column BindingEditor and Settings bounds, dynamic Large text scaling,
/// and non-clipping card minimum heights.
final class TwoColumnLayoutTests: XCTestCase {

    // MARK: - Window floor & launch clamp (D-80 Law 5)

    func testWindowFloorAndDefaultDimensionsMatchD80() {
        XCTAssertEqual(DishSize.windowMinWidth, 640)
        XCTAssertEqual(DishSize.windowMinHeight, 560)
        XCTAssertEqual(DishSize.windowDefaultWidth, 1040)
        XCTAssertEqual(DishSize.windowDefaultHeight, 660)
        XCTAssertEqual(DishSize.contentMaxReading, 680)
        XCTAssertEqual(DishSize.contentMaxGrid, 1440)
        XCTAssertEqual(DishSize.sheetMaxWidth, 560)
        XCTAssertEqual(DishSize.setupColumn, 600)
        XCTAssertEqual(DishSize.desktopCardWidth, 340)
    }

    func testLaunchWindowHeightClampsToAvailableScreenHeightMinus24() {
        XCTAssertEqual(launchWindowSize(availableScreenHeight: nil), CGSize(width: 1040, height: 660))
        XCTAssertEqual(launchWindowSize(availableScreenHeight: 900), CGSize(width: 1040, height: 660))
        XCTAssertEqual(launchWindowSize(availableScreenHeight: 684), CGSize(width: 1040, height: 660))
        XCTAssertEqual(launchWindowSize(availableScreenHeight: 620), CGSize(width: 1040, height: 596))
        XCTAssertEqual(launchWindowSize(availableScreenHeight: 600), CGSize(width: 1040, height: 576))
        XCTAssertEqual(launchWindowSize(availableScreenHeight: 566), CGSize(width: 1040, height: 560))
    }

    // MARK: - Monotonic reactive rail collapse (D-80 Law 1)

    func testRailAutoCollapseThresholdIsExactly993AtDefaultScale() {
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 640))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 940))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 941))
        XCTAssertTrue(railAutoCollapseNeeded(windowWidth: 992))
        XCTAssertFalse(railAutoCollapseNeeded(windowWidth: 993))
        XCTAssertFalse(railAutoCollapseNeeded(windowWidth: 1040))
    }

    func testCardGridColumnsNeverDropBackwardsAsWindowWidens() {
        var previousColumns = 0
        for width in 640 ... 3440 {
            let windowWidth = CGFloat(width)
            let collapsed = railAutoCollapseNeeded(windowWidth: windowWidth)
            let rail = collapsed ? Dish.DishSize.railCompact : Dish.DishSize.railExpanded
            let paneWidth = windowWidth - rail - DishSize.hairline
            let canvasWidth = min(paneWidth - 2 * DishSpace.page - 16, DishSize.contentMaxGrid)
            let columns = desktopCardGridColumns(availableWidth: canvasWidth)
            XCTAssertGreaterThanOrEqual(
                columns,
                previousColumns,
                "widening to \(width) pt must never drop columns from \(previousColumns) to \(columns)"
            )
            previousColumns = columns
        }
        XCTAssertEqual(desktopCardGridColumns(availableWidth: 523), 1, "640 pt window fits 1 clean 340 pt card")
        XCTAssertEqual(desktopCardGridColumns(availableWidth: 692), 2, "993 pt window holds 2 full 340 pt cards beside expanded rail")
        XCTAssertEqual(desktopCardGridColumns(availableWidth: DishSize.contentMaxGrid), 4, "1440 pt grid cap holds 4 desktop cards")
    }

    // MARK: - TwoColumnLayout: BindingEditor (>= 720) & Settings (>= 1040)

    func testBindingEditorSwitchesToTwoColumnsAt720ContentPaneWidth() {
        XCTAssertEqual(DishSize.bindingTwoColumnBreakpoint, 720)
        XCTAssertEqual(TwoColumnLayout.columnCount(width: 719, breakpoint: DishSize.bindingTwoColumnBreakpoint), 1)
        XCTAssertEqual(TwoColumnLayout.columnCount(width: 720, breakpoint: DishSize.bindingTwoColumnBreakpoint), 2)

        // Default 1040×660 window leaves 803 pt content pane beside expanded 236 pt rail -> 2 columns.
        let defaultPaneWidth = Dish.DishSize.windowDefaultWidth - Dish.DishSize.railExpanded - Dish.DishSize.hairline
        XCTAssertEqual(defaultPaneWidth, 803)
        XCTAssertEqual(TwoColumnLayout.columnCount(width: defaultPaneWidth, breakpoint: Dish.DishSize.bindingTwoColumnBreakpoint), 2)

        // Monotonic across rail expand boundary (992 -> 993): pane stays >= 720 pt (756 pt).
        let expandPaneWidth = 993 - Dish.DishSize.railExpanded - Dish.DishSize.hairline
        XCTAssertEqual(TwoColumnLayout.columnCount(width: expandPaneWidth, breakpoint: Dish.DishSize.bindingTwoColumnBreakpoint), 2)

        // Minimum 640×560 window leaves 587 pt content pane beside compact 52 pt rail -> 1 column.
        let minPaneWidth = Dish.DishSize.windowMinWidth - Dish.DishSize.railCompact - Dish.DishSize.hairline
        XCTAssertEqual(minPaneWidth, 587)
        let narrow = TwoColumnLayout.metrics(
            paneWidth: minPaneWidth,
            breakpoint: Dish.DishSize.bindingTwoColumnBreakpoint,
            spacing: Dish.DishSpace.s8,
            singleColumnMaxWidth: Dish.DishSize.contentMaxReading,
            maxGridWidth: Dish.DishSize.contentMaxGrid,
            horizontalPadding: Dish.DishSpace.page
        )
        XCTAssertEqual(narrow.columns, 1)
        XCTAssertEqual(narrow.columnWidth, 539)
    }

    func testSettingsCapsSingleColumnTo680AndTwoColumnTo1440() {
        XCTAssertEqual(DishSize.wideBreakpoint, 1040)
        XCTAssertEqual(TwoColumnLayout.columnCount(width: 1039, breakpoint: DishSize.wideBreakpoint), 1)
        XCTAssertEqual(TwoColumnLayout.columnCount(width: 1040, breakpoint: DishSize.wideBreakpoint), 2)

        let singleWide = TwoColumnLayout.metrics(
            paneWidth: 900,
            breakpoint: DishSize.wideBreakpoint,
            spacing: DishSpace.page,
            singleColumnMaxWidth: DishSize.contentMaxReading,
            maxGridWidth: DishSize.contentMaxGrid,
            horizontalPadding: DishSpace.page
        )
        XCTAssertEqual(singleWide.columns, 1)
        XCTAssertEqual(singleWide.columnWidth, DishSize.contentMaxReading)

        let ultrawide = TwoColumnLayout.metrics(
            paneWidth: 3200,
            breakpoint: DishSize.wideBreakpoint,
            spacing: DishSpace.page,
            singleColumnMaxWidth: DishSize.contentMaxReading,
            maxGridWidth: DishSize.contentMaxGrid,
            horizontalPadding: DishSpace.page
        )
        XCTAssertEqual(ultrawide.columns, 2)
        XCTAssertEqual(ultrawide.columnWidth, (DishSize.contentMaxGrid - DishSpace.page) / 2)
    }

    // MARK: - Large text scaling & non-clipping card height floor (D-25, D-80)

    func testEveryDishTypeRoleStepsUpInLargeTextMode() {
        for role in DishTypeRole.allCases {
            let defaultFont = DishFont.scaled(role, for: .default)
            let largeFont = DishFont.scaled(role, for: .large)
            XCTAssertNotEqual(largeFont, defaultFont, "\(role) must scale distinctly in Large text mode")
        }
        XCTAssertEqual(
            DishFont.scaled(.monoDetail, for: .large, tabular: true),
            DishTokens.DishFont.Large.monoDetail.dishTabular
        )
        XCTAssertEqual(
            DishFont.scaled(.caption, for: .large, weight: .bold),
            DishTokens.DishFont.Large.caption.weight(.bold)
        )
        XCTAssertGreaterThan(PinCells.cellWidth(for: .large), PinCells.cellWidth(for: .default))
        XCTAssertGreaterThan(PinCells.cellHeight(for: .large), PinCells.cellHeight(for: .default))
    }

    func testMinHeightBoxRespectsFloorWithoutClippingTallerContent() {
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 140, minHeight: DishSize.controllerCardHeightDefault), 178)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 140, minHeight: DishSize.bindingCardHeightDefault), 218)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 200, minHeight: DishSize.controllerCardHeightDefault), 200)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 227, minHeight: DishSize.controllerCardHeightLarge), 227)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 227, minHeight: DishSize.bindingCardHeightLarge), 250)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 138, minHeight: DishSize.pcCardHeightDefault), 138)
        XCTAssertEqual(MinHeightBox.resolvedHeight(intrinsicHeight: 162, minHeight: DishSize.pcCardHeightLarge), 162)
    }
}

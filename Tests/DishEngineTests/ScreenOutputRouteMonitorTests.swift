// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreAudio
import XCTest
@testable import DishEngine

final class ScreenOutputRouteMonitorTests: XCTestCase {

    func testDisplayAudioTransportsAreNotClassifiedAsRemovableHeadphones() {
        XCTAssertTrue(ScreenOutputRouteMonitor.isDisplayAudioTransport(kAudioDeviceTransportTypeHDMI))
        XCTAssertTrue(ScreenOutputRouteMonitor.isDisplayAudioTransport(kAudioDeviceTransportTypeDisplayPort))
        XCTAssertFalse(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeHDMI))
        XCTAssertFalse(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeDisplayPort))
        XCTAssertTrue(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeBluetooth))
        XCTAssertTrue(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeBluetoothLE))
        XCTAssertTrue(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeUSB))
        XCTAssertTrue(ScreenOutputRouteMonitor.isRemovableHeadphoneTransport(kAudioDeviceTransportTypeAirPlay))
    }

    func testHdmiAndDisplayPortRenegotiationsDoNotStopPcSoundWhenAnotherOutputExists() {
        XCTAssertFalse(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: false,
                previousWasDisplay: true,
                previousAlive: false,
                hasNextDevice: true
            )
        )
        XCTAssertFalse(
            ScreenOutputRouteMonitor.shouldStopOnDeviceAliveLost(
                wasDisplay: true,
                hasNextDevice: true
            )
        )
    }

    func testRemovableHeadphoneUnplugAndTotalOutputLossStillStopPcSound() {
        XCTAssertTrue(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: true,
                previousWasDisplay: false,
                previousAlive: true,
                hasNextDevice: true
            )
        )
        XCTAssertTrue(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: false,
                previousWasDisplay: true,
                previousAlive: false,
                hasNextDevice: false
            )
        )
        XCTAssertTrue(
            ScreenOutputRouteMonitor.shouldStopOnDeviceAliveLost(
                wasDisplay: false,
                hasNextDevice: true
            )
        )
        XCTAssertTrue(
            ScreenOutputRouteMonitor.shouldStopOnDeviceAliveLost(
                wasDisplay: true,
                hasNextDevice: false
            )
        )
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishCore
@testable import DishEngine

/// Test-only action forwarders on `AppContainer` delegating directly to the
/// Layer-3 domain coordinators and 6 `@Observable` UI stores.
@MainActor
extension AppContainer {

    // MARK: - Discovery, Pairing & Custom Connections

    func startScan() {
        coordinators.discovery.startScan()
    }

    func scanAllConnections() {
        connections.scanAll()
    }

    @discardableResult
    func scanIfPermitted() -> Bool {
        connections.scanIfPermitted()
    }

    func primeLocalNetwork() {
        connections.primeLocalNetwork()
    }

    func markLocalNetworkPrimed() {
        coordinators.discovery.markLocalNetworkPrimed()
    }

    func setDiscoverySurface(_ surface: DiscoverySurface, active: Bool) {
        coordinators.discovery.setDiscoverySurface(surface, active: active)
    }

    func beginPairing(_ server: DiscoveredServer) {
        coordinators.discovery.beginPairing(server)
    }

    func beginPairing(serverId: String) {
        coordinators.discovery.beginPairing(serverId: serverId)
    }

    func submitPin(_ serverId: String, pin: String) {
        coordinators.discovery.submitPin(serverId, pin: pin)
    }

    func newCode(_ serverId: String) {
        coordinators.discovery.newCode(serverId)
    }

    func cancelPairing(_ serverId: String) {
        coordinators.discovery.cancelPairing(serverId)
    }

    func cancelMoonlightPairing(_ hostId: String) {
        coordinators.discovery.cancelMoonlightPairing(hostId)
    }

    func pairConnection(_ id: String) {
        coordinators.discovery.pairConnection(id)
    }

    func leftConnections() {
        coordinators.discovery.leftConnections()
    }

    func reportPairingFailure(serverId: String, _ failure: ConnectionFailure) {
        coordinators.discovery.reportPairingFailure(serverId: serverId, failure)
    }

    func connect(_ server: DiscoveredServer) {
        coordinators.discovery.connect(server)
    }

    func disconnect(_ id: String) {
        coordinators.discovery.disconnect(id)
    }

    func reconnect(_ id: String) {
        coordinators.discovery.reconnect(id)
    }

    func forget(_ id: String) {
        coordinators.discovery.forget(id)
    }

    func requestForget(_ id: String) {
        coordinators.discovery.requestForget(id)
    }

    func confirmForget() {
        coordinators.discovery.confirmForget()
    }

    func cancelForget() {
        coordinators.discovery.cancelForget()
    }

    func perform(_ action: SatelliteRowAction, on id: String) {
        coordinators.discovery.perform(action, on: id)
    }

    func pickMoonlightApp(_ hostId: String, appId: String) {
        coordinators.discovery.pickMoonlightApp(hostId, appId: appId)
    }

    func setMoonlightApp(_ hostId: String, appId: String, appName: String) {
        runtime.moonlight.rememberApp(hostId: hostId, appId: appId, appName: appName)
    }

    @discardableResult
    func connectManual(_ text: String) -> Bool {
        coordinators.discovery.connectManual(text)
    }

    @discardableResult
    func addByAddress(_ field: AddressField, _ text: String) -> Bool {
        coordinators.discovery.addByAddress(field, text)
    }

    func clearAddressError() {
        coordinators.discovery.clearAddressError()
    }

    func openCustomConnection(
        proto: CustomConnectionProtocol = .auto,
        initialAddress: String = "",
        initialUdpPort: String = ""
    ) {
        connections.openCustomConnection(proto: proto, initialAddress: initialAddress, initialUdpPort: initialUdpPort)
    }

    func dismissCustomConnection() {
        connections.dismissCustomConnection()
    }

    func cancelCustomConnection() {
        coordinators.customConnection.cancelCustomConnection()
    }

    func connectCustomConnection(_ request: CustomConnectionRequest) async -> CustomConnectionOutcome {
        await connections.connectCustomConnection(request)
    }

    func editConnectionAddress(connectionId: String, request: CustomConnectionRequest) async -> EditAddressResult {
        await connections.editConnectionAddress(connectionId: connectionId, request: request)
    }

    // MARK: - Controllers, Binding, Setup & Dead Zones

    func bind(slotId: String, connectionId: String) {
        controllers.bind(slotId: slotId, connectionId: connectionId)
    }

    func unbind(slotId: String) {
        controllers.unbind(slotId: slotId)
    }

    func unbindFromDraft() {
        controllers.unbindFromDraft()
    }

    func undoUnbindAndBind(slotId: String, connectionId: String) {
        controllers.undoUnbindAndBind(slotId: slotId, connectionId: connectionId)
    }

    func forgetController(slotId: String) {
        controllers.forgetController(slotId: slotId)
    }

    func editBinding(_ event: BindingDraftEvent) {
        controllers.editBinding(event)
    }

    func applyBinding(_ draft: BindingDraft) {
        controllers.applyBinding(draft)
    }

    func cancelApply() {
        controllers.cancelApply()
    }

    func dismissApply() {
        controllers.dismissApply()
    }

    func retryBinding(slotId: String, connectionId: String) {
        controllers.retryBinding(slotId: slotId, connectionId: connectionId)
    }

    func setEmulatedType(slotId: String, type: Int?) {
        coordinators.binding.setEmulatedType(slotId: slotId, type: type)
    }

    func setSlotSwitch(_ feature: SlotSwitch, on: Bool, slotId: String) {
        controllers.setSlotSwitch(feature, on: on, slotId: slotId)
    }

    func setSlotLightbarMode(_ mode: LightbarMode, slotId: String) {
        controllers.setSlotLightbarMode(mode, slotId: slotId)
    }

    func setTouchpadPick(_ pick: TouchpadPick, slotId: String) {
        controllers.setTouchpadPick(pick, slotId: slotId)
    }

    func setMicMuted(_ muted: Bool, slotId: String) {
        controllers.setMicMuted(muted, slotId: slotId)
    }

    func setStickDeadzone(percent: Int, slotId: String) {
        controllers.setStickDeadzone(percent: percent, slotId: slotId)
    }

    func setTriggerDeadzone(percent: Int, slotId: String) {
        controllers.setTriggerDeadzone(percent: percent, slotId: slotId)
    }

    func resetDeadzones(slotId: String) {
        controllers.resetDeadzones(slotId: slotId)
    }

    @discardableResult
    func pickInputPath(slotId: String, _ source: InputSource) -> Bool {
        controllers.pickInputPath(slotId: slotId, source)
    }

    func startInputCheck(slotId: String) {
        controllers.startInputCheck(slotId: slotId)
    }

    func pauseEditBindingDiscovery() {
        controllers.pauseEditBindingDiscovery()
    }

    func currentChoice(_ slotId: String) -> BindingChoice {
        coordinators.binding.currentChoice(slotId)
    }

    func resolveCurrentSlotId(_ slotId: String) -> String {
        coordinators.binding.resolveCurrentSlotId(slotId)
    }

    func refreshOfflineSlots() {
        coordinators.slotComposition.refreshOfflineSlots()
    }

    func handleTwinSlotMigrated(from oldSlotId: String, to newSlotId: String, identity: LogicalPadIdentity) {
        coordinators.slotComposition.handleTwinSlotMigrated(from: oldSlotId, to: newSlotId, identity: identity)
    }

    func pickSetupPad(_ slotId: String) {
        connections.pickSetupPad(slotId)
    }

    func pickSetupDestination(_ connectionId: String) {
        connections.pickSetupDestination(connectionId)
    }

    func editSetup(_ event: BindingDraftEvent) {
        connections.editSetup(event)
    }

    func setupNext() {
        connections.setupNext()
    }

    func setupBack() {
        connections.setupBack()
    }

    func startSetupOver() {
        connections.startSetupOver()
    }

    // MARK: - Play, Wake-on-LAN, Stream Settings, Lifecycle & Diagnostics

    func playApp(connectionId: String, appId: String) {
        playSession.playApp(connectionId: connectionId, appId: appId)
    }

    func launchPlayAppNow(connectionId: String, appId: String) {
        coordinators.playSession.launchPlayAppNow(connectionId: connectionId, appId: appId)
    }

    func showScreenHere(connectionId: String) {
        playSession.showScreenHere(connectionId: connectionId)
    }

    func showScreenOnCast(connectionId: String, targetId: String) {
        playSession.showScreenOnCast(connectionId: connectionId, targetId: targetId)
    }

    func togglePlayTelemetryHud() {
        playSession.toggleTelemetryHud()
    }

    func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        coordinators.playSession.setPlayTelemetryHudEnabled(enabled)
    }

    func syncPlayInputSink() {
        coordinators.playInput.syncPlayInputSink()
    }

    func sendPlayKey(macKeyCode: UInt16, down: Bool, modifiers: HidModifierMask, isRepeat: Bool) {
        coordinators.playInput.sendPlayKey(macKeyCode: macKeyCode, down: down, modifiers: modifiers, isRepeat: isRepeat)
    }

    func sendPlayPointerAbs(x: UInt16, y: UInt16) {
        coordinators.playInput.sendPlayPointerAbs(x: x, y: y)
    }

    func sendPlayPointerRel(dx: Int16, dy: Int16) {
        coordinators.playInput.sendPlayPointerRel(dx: dx, dy: dy)
    }

    func sendPlayMouseButton(button: UInt8, down: Bool) {
        coordinators.playInput.sendPlayMouseButton(button: button, down: down)
    }

    func wakePc(connectionId: String, thenPlayAppId: String? = nil) {
        coordinators.wakeOnLan.wakePc(connectionId: connectionId, thenPlayAppId: thenPlayAppId)
    }

    func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate {
        connections.hostCapabilityGate(for: connectionId)
    }

    func saveLiveVideoSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        coordinators.streamSettings.saveLiveVideoSettingsForPc(connectionId: connectionId, settings: settings)
    }

    func saveLiveAudioSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        coordinators.streamSettings.saveLiveAudioSettingsForPc(connectionId: connectionId, settings: settings)
    }

    func pageAppeared(_ page: ObservedPage) {
        settings.pageAppeared(page)
    }

    func pageDisappeared(_ page: ObservedPage) {
        settings.pageDisappeared(page)
    }

    func windowAppeared() {
        settings.windowAppeared()
    }

    func windowDisappeared() {
        settings.windowDisappeared()
    }

    func handlePlayWindowClosed() {
        coordinators.lifecycle.handlePlayWindowClosed()
    }

    func setPlayWindowOcclusion(_ occluded: Bool) {
        coordinators.lifecycle.setPlayWindowOcclusion(occluded)
    }

    func handleDisplaysDidSleep() {
        coordinators.lifecycle.handleDisplaysDidSleep()
    }

    func handleDisplaysDidWake() {
        coordinators.lifecycle.handleDisplaysDidWake()
    }

    func setThemeMode(_ mode: ThemeMode) {
        settings.apply(.themeMode(mode))
    }

    func setRunInBackground(_ on: Bool) {
        settings.apply(.runInBackground(on))
    }

    func setKeepAwakeMode(_ mode: KeepAwakeMode) {
        settings.apply(.keepAwakeMode(mode))
    }

    func setIdleTimeoutMinutes(_ minutes: Int) {
        settings.apply(.idleTimeoutMinutes(minutes))
    }

    func setKeepDisplayAwake(_ on: Bool) {
        settings.apply(.keepDisplayAwake(on))
    }

    func setCrashReportsShared(_ on: Bool) {
        settings.apply(.crashReportsShared(on))
    }

    func setUpdateChecksEnabled(_ on: Bool) {
        settings.apply(.updateChecksEnabled(on))
    }

    func skipAvailableUpdate() {
        settings.apply(.skipAvailableUpdate)
    }

    func setRumbleForwarded(_ on: Bool) {
        settings.apply(.rumbleForwarded(on))
    }

    func setTouchpadForwarded(_ on: Bool) {
        settings.apply(.touchpadForwarded(on))
    }

    func setMotionForwarded(_ on: Bool) {
        settings.apply(.motionForwarded(on))
    }

    func setLightbarMode(_ mode: LightbarMode) {
        settings.apply(.lightbarMode(mode))
    }

    func writeDiagnosticsBundle() -> URL? {
        diagnostics.writeDiagnosticsBundle()
    }

    func supportReportPreview(_ draft: SupportReportDraft) -> String {
        diagnostics.supportReportPreview(draft)
    }

    func writeSupportReport(_ draft: SupportReportDraft) -> URL? {
        diagnostics.writeSupportReport(draft)
    }

    func supportReportData(_ draft: SupportReportDraft, atMs: Int64) -> Data {
        coordinators.diagnostics.supportReportData(draft, atMs: atMs)
    }

    func discardCrashLog() {
        diagnostics.discardCrashLog()
    }

    func answerTestOutcome(slotId: String, worked: Bool) {
        diagnostics.answerTestOutcome(slotId: slotId, worked: worked)
    }

    func runFeedbackTest(_ test: FeedbackTest, slotId: String) {
        diagnostics.runFeedbackTest(test, slotId: slotId)
    }

    func playTestTone(slotId: String) {
        diagnostics.playTestTone(slotId: slotId)
    }

    func playHapticsTone(slotId: String) {
        diagnostics.playHapticsTone(slotId: slotId)
    }

    func startMicMeter(slotId: String) {
        diagnostics.startMicMeter(slotId: slotId)
    }

    func skipButtonCheckStep() {
        diagnostics.skipButtonCheckStep()
    }

    func resetButtonCheck() {
        diagnostics.resetButtonCheck()
    }

    func restartButtonCheck() {
        diagnostics.restartButtonCheck()
    }

    func nextSupportStep() {
        diagnostics.nextSupportStep()
    }

    func skipSupportStep() {
        diagnostics.skipSupportStep()
    }
}

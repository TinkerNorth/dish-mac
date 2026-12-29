// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Forwarding facade methods on `MoonlightConnectionManager` delegating to
/// `discovery`, `prober`, `pairing`, `memory`, and `sessions`.
extension MoonlightConnectionManager {

    // MARK: - Discovery & Probing

    func discoverOutcome() async -> BonjourScan.Outcome<MoonlightHost> {
        await discovery.runDiscoverOutcome()
    }

    func startDiscovery(onUserDenied: (@MainActor () -> Void)? = nil) {
        discovery.startDiscovery(onUserDenied: onUserDenied)
    }

    func startContinuousDiscovery() {
        discovery.startContinuousDiscovery()
    }

    func stopContinuousDiscovery(cancelExplicitScan: Bool = false) {
        discovery.stopContinuousDiscovery(cancelExplicitScan: cancelExplicitScan)
    }

    func addManualHost(_ address: String) {
        discovery.addManualHost(address)
    }

    func probe(_ host: MoonlightHost) async -> MoonlightProbe {
        await prober.probe(host)
    }

    func plainServerInfo(_ endpoint: MoonlightEndpoint) async -> MoonlightServerInfo? {
        await prober.plainServerInfo(endpoint)
    }

    func fetchAppList(_ host: MoonlightHost) async -> [MoonlightApp]? {
        await prober.fetchAppList(host)
    }

    func fetchAppAsset(_ host: MoonlightHost, appId: String) async -> AppArtFetchResult {
        await prober.fetchAppAsset(host, appId: appId)
    }

    func isPaired(_ host: MoonlightHost) async -> Bool {
        await prober.isPaired(host)
    }

    func probeAndConnectCustom(address: String, httpPort: UInt16) async -> CustomProbeOutcome {
        await prober.probeAndConnectCustom(address: address, httpPort: httpPort)
    }

    func editRememberedAddress(
        hostId: String,
        address: String,
        httpPort: UInt16
    ) async -> (outcome: CustomProbeOutcome, migratedId: String?) {
        await prober.editRememberedAddress(hostId: hostId, address: address, httpPort: httpPort)
    }

    // MARK: - Pairing

    var pairingGenerations: [String: Int] {
        pairing.pairingGenerations
    }

    var pairingTasks: [String: Task<Bool, Never>] {
        pairing.pairingTasks
    }

    var customPairingTask: Task<Bool, Never>? {
        pairing.customPairingTask
    }

    var customPairingHostId: String? {
        pairing.customPairingHostId
    }

    @discardableResult
    func startPairing(_ host: MoonlightHost) -> Task<Bool, Never> {
        pairing.startPairing(host)
    }

    func startCustomPairing(_ host: MoonlightHost) {
        pairing.startCustomPairing(host)
    }

    @discardableResult
    func cancelCustomPairing() -> String? {
        pairing.cancelCustomPairing()
    }

    func pairHost(_ host: MoonlightHost) async -> Bool {
        await pairing.pairHost(host)
    }

    func cancelPairing(hostId: String) {
        pairing.cancelPairing(hostId: hostId)
    }

    func pairWithApolloOtp(host: MoonlightHost, pin: String, passphrase: String, clientName: String) async -> Bool {
        await pairing.pairWithApolloOtp(host: host, pin: pin, passphrase: passphrase, clientName: clientName)
    }

    static func asciiFromHex(_ hex: String) -> String? {
        MoonlightPairingCoordinator.asciiFromHex(hex)
    }

    // MARK: - Memory & Persistence

    var rememberedBindings: [RememberedMoonlightBinding] {
        memory.rememberedBindings
    }

    func rememberInterest(_ host: MoonlightHost) {
        memory.rememberInterest(host)
    }

    func rememberInterest(hostId: String) {
        memory.rememberInterest(hostId: hostId)
    }

    func rememberApp(hostId: String, appId: String, appName: String) {
        memory.rememberApp(hostId: hostId, appId: appId, appName: appName)
    }

    func rememberedEmulatedType(hostId: String) -> UInt8 {
        memory.rememberedEmulatedType(hostId: hostId)
    }

    func setEmulatedType(hostId: String, type: UInt8) {
        memory.setEmulatedType(hostId: hostId, type: type)
    }

    package func rememberedAppId(hostId: String) -> String {
        memory.rememberedAppId(hostId: hostId)
    }

    package func rememberedAppName(hostId: String) -> String {
        memory.rememberedAppName(hostId: hostId)
    }

    func rememberBinding(slotId: String, hostId: String, controllerType: Int) {
        memory.rememberBinding(slotId: slotId, hostId: hostId, controllerType: controllerType)
    }

    func forgetBinding(slotId: String) {
        memory.forgetBinding(slotId: slotId)
    }

    func publishRemembered() {
        memory.publishRemembered()
    }

    // MARK: - Sessions, Screen Streams & Forget

    var desired: [String: [MoonlightPadRequest]] {
        sessions.state.desired
    }

    var userDisconnectedHostIds: Set<String> {
        get { sessions.state.userDisconnectedHostIds }
        set { sessions.state.userDisconnectedHostIds = newValue }
    }

    func awaitQuiet() async {
        await sessions.awaitQuiet()
    }

    func applyDesired(_ desired: [String: [MoonlightPadRequest]]) {
        sessions.applyDesired(desired)
    }

    func retrySessions(hostId: String? = nil) {
        sessions.retrySessions(hostId: hostId)
    }

    func clearUserDisconnected(_ hostId: String) {
        sessions.clearUserDisconnected(hostId)
    }

    func refreshHostOnWake(_ hostId: String) async {
        await sessions.refreshHostOnWake(hostId)
    }

    func reconnectHost(_ hostId: String) {
        sessions.reconnectHost(hostId)
    }

    func disconnect(hostId: String) {
        sessions.disconnect(hostId: hostId)
    }

    func stopAndDropConnection(hostId: String) {
        sessions.stopAndDropConnection(hostId: hostId)
    }

    func stopSessionsForSleep() {
        sessions.stopSessionsForSleep()
    }

    func quitHostApp(_ host: MoonlightHost) {
        sessions.quitHostApp(host)
    }

    func forget(hostId: String) {
        sessions.forget(hostId: hostId)
    }

    func startScreenStream(
        hostId: String,
        appId: String,
        appName: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) {
        sessions.startScreenStream(hostId: hostId, appId: appId, appName: appName, config: config, frameMailbox: frameMailbox)
    }

    func reconfigureScreenStream(
        hostId: String,
        config: MoonlightStreamConfig,
        frameMailbox: ScreenFrameMailbox
    ) async -> Bool {
        await sessions.reconfigureScreenStream(hostId: hostId, config: config, frameMailbox: frameMailbox)
    }

    func stopScreenStream(hostId: String) {
        sessions.stopScreenStream(hostId: hostId)
    }

    func cancelActiveApp(hostId: String) async {
        await sessions.cancelActiveApp(hostId: hostId)
    }

    static func rikeyId(from bytes: Data) -> Int32 {
        MoonlightSessionOrchestrator.rikeyId(from: bytes)
    }
}

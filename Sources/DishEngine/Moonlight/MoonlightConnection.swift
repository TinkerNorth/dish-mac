// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One Moonlight host as the dish holds it, the sibling of WifiConnection:
// the session's lifecycle as the pure reducer's state, the pads the
// bindings put on it, and the live session with its clocks. The manager
// owns pairing and launch and runs the reducer's effects; this owns the
// pads and the hot path. ONE SESSION PER HOST, reference counted by the
// bindings pointing at it: a Moonlight session carries up to four pads on
// one stream, so the first binding starts it, later bindings only announce
// their own pad, and the last unbind is what tears it down.

import Combine
import DishCore
import Foundation

/// The live session as the connection drives it: the control session in production.
protocol MoonlightLiveSession: MoonlightPadSending, Sendable {
    var roundTripMs: Int64? { get }
    var linkReport: String { get }
    func tick()
    func stop()
    func beginStop()
    func finishStop()
    func sendControlPlaintext(_ plaintext: Data)
    func sendControlPlaintextDeferred(_ plaintext: Data)
}

extension MoonlightLiveSession {
    func beginStop() {
        stop()
    }

    func finishStop() {}
    func sendControlPlaintext(_: Data) {}
    func sendControlPlaintextDeferred(_ plaintext: Data) {
        sendControlPlaintext(plaintext)
    }
}

@MainActor
final class MoonlightConnection: Identifiable {
    /// ENet's retransmits and pings, and the protocol's own keepalive, are
    /// paced from this clock.
    static let tickIntervalMs = 50

    let id: String
    private(set) var host: MoonlightHost {
        didSet { changed.send() }
    }

    private(set) var machine = MoonlightSessionMachineState() {
        didSet { changed.send() }
    }

    private(set) var pads: [MoonlightPadTable.Pad] = [] {
        didSet { changed.send() }
    }

    /// The app the session settled on, so a later binding can say what it
    /// is joining instead of guessing from the remembered pick.
    private(set) var sessionAppId: String? {
        didSet { changed.send() }
    }

    private(set) var sessionAppName: String? {
        didSet { changed.send() }
    }

    let changed = PassthroughSubject<Void, Never>()
    /// The hot path, read on the controller threads.
    nonisolated let link: MoonlightPadLink

    /// Rumble, trigger rumble and the lamp for the pad a host event names;
    /// installed from the main actor through a lock-free mailbox and read
    /// exclusively on `ThreadRole.moonlightUdp` with zero locks.
    private nonisolated let feedbackSlot = MoonlightFeedbackSlot()
    /// Runs the effects of an event the link raised itself: the host's
    /// goodbye, a dead link.
    private var effectsRunner: (([MoonlightSessionEffect]) -> Void)?
    private var session: MoonlightLiveSession?
    private var pinger: MoonlightMediaPinger?
    private(set) var mediaSession: MoonlightMediaSession?
    private var ticker: DispatchSourceTimer?
    private let tickQueue = ThreadRole.heartbeat.queue(label: "dish.moonlight.tick", qos: .userInteractive)
    private static let lifecycleQueue = DispatchQueue(
        label: "dish.moonlight.lifecycle",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private nonisolated let hdrModeSlot = WaitFreeBox<HdrHandlerBox>(nil, name: "moonlight.hdrMode")
    private nonisolated let controlSessionSlot = WaitFreeBox<LiveSessionBox>(nil, name: "moonlight.controlSession")

    init(id: String, host: MoonlightHost, link: MoonlightPadLink = MoonlightPadLink()) {
        self.id = id
        self.host = host
        self.link = link
    }

    var phase: MoonlightSessionPhase {
        machine.phase
    }

    var isStreaming: Bool {
        machine.phase == .streaming
    }

    /// A session being brought up or live: a converge waits or announces,
    /// never opens a second.
    var hasSession: Bool {
        !moonlightSessionNeedsStart(machine.phase)
    }

    var padCount: Int {
        link.count
    }

    var hasRoom: Bool {
        !link.isFull
    }

    var controlRoundTripMs: Int64? {
        session?.roundTripMs
    }

    func updateHost(_ host: MoonlightHost) {
        self.host = host
    }

    func setFeedbackHandler(_ handler: @escaping @Sendable (MoonlightEvent) -> Void) {
        feedbackSlot.set(handler)
    }

    func setEffectsRunner(_ runner: @escaping ([MoonlightSessionEffect]) -> Void) {
        effectsRunner = runner
    }

    func setHdrModeHandler(_ handler: (@Sendable (Bool, MoonlightHdrMetadata?) -> Void)?) {
        hdrModeSlot.store(handler.map(HdrHandlerBox.init))
    }

    nonisolated func sendControlPlaintext(_ plaintext: Data) {
        controlSessionSlot.withValue { $0?.session.sendControlPlaintext(plaintext) }
    }

    func attachMediaSession(_ media: MoonlightMediaSession?) {
        let oldMedia = mediaSession
        mediaSession = media
        oldMedia?.requestStop()
        oldMedia?.clearFrameMailbox()
        let oldPinger: MoonlightMediaPinger?
        if let media {
            oldPinger = pinger
            pinger = nil
            setHdrModeHandler { enabled, metadata in
                media.setHdr10(enabled, metadata: metadata)
            }
        } else {
            oldPinger = nil
            setHdrModeHandler(nil)
        }
        Self.lifecycleQueue.async {
            oldMedia?.stop()
            oldMedia?.clearFrameMailbox()
            oldPinger?.stop()
            media?.start()
        }
    }

    // MARK: - The lifecycle

    /// One step of the session's lifecycle; the effects are the manager's to
    /// run. The reducer ignores a stray late completion, so a phase is never
    /// corrupted by one.
    func apply(_ event: MoonlightSessionEvent) -> [MoonlightSessionEffect] {
        let reduction = reduceMoonlightSession(machine, event)
        guard let next = reduction.next else { return [] }
        machine = next
        return reduction.effects
    }

    /// The `startStreaming` effect: the connected session adopted, every
    /// pad announced on it at rest, its clocks ticking, the media pings
    /// running on.
    func adopt(session: MoonlightLiveSession, pinger: MoonlightMediaPinger?, appId: String?, appName: String?) {
        self.session = session
        controlSessionSlot.store(LiveSessionBox(session))
        self.pinger = pinger
        sessionAppId = appId
        sessionAppName = appName
        link.install(session)
        startTicking(session)
    }

    /// The `sendTermination` effect: the session is told it is ending without blocking `@MainActor`.
    func sendTermination() {
        guard let current = session else { return }
        current.beginStop()
        Self.lifecycleQueue.async {
            current.finishStop()
        }
    }

    /// The `teardown` effect: the clocks and the pings stopped, the session
    /// stopped and forgotten, the host-side pad state forgotten. Blocking thread
    /// joins run off `@MainActor` on `lifecycleQueue`.
    func teardown() {
        ticker?.cancel()
        ticker = nil
        let oldMedia = mediaSession
        mediaSession = nil
        setHdrModeHandler(nil)
        let oldPinger = pinger
        pinger = nil
        controlSessionSlot.store(nil)
        let oldSession = session
        session = nil
        link.clear()
        oldMedia?.requestStop()
        oldMedia?.clearFrameMailbox()
        oldSession?.beginStop()
        Self.lifecycleQueue.async {
            oldMedia?.stop()
            oldMedia?.clearFrameMailbox()
            oldPinger?.stop()
            oldSession?.finishStop()
        }
    }

    // MARK: - Pads

    func acquirePad(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        defer { pads = link.pads }
        return link.acquire(slotId, as: wanted)
    }

    /// Drop the slot's pad and report how many remain.
    func releasePad(_ slotId: String) -> Int {
        defer { pads = link.pads }
        return link.release(slotId)
    }

    func reannouncePad(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        defer { pads = link.pads }
        return link.reannounce(slotId, as: wanted)
    }

    func pad(for slotId: String) -> MoonlightPadTable.Pad? {
        link.pad(for: slotId)
    }

    // MARK: - From the link's queues

    /// What the host says on the control stream, on the transport's queue:
    /// a motion request is the link's, a termination the lifecycle's, the
    /// rest is feedback for a pad.
    nonisolated func receive(_ event: MoonlightEvent) {
        switch event {
        case let .motionRequest(controller, rateHz, type):
            link.onMotionRequest(controller: controller, rateHz: rateHz, type: type)
        case .termination:
            Task { @MainActor in self.linkEvent(.hostTerminated) }
        case let .hdrMode(enabled, metadata):
            hdrModeSlot.withValue { $0?.handle(enabled, metadata) }
        case .rumble, .rumbleTriggers, .rgbLed, .adaptiveTriggers, .playerLeds:
            feedbackSlot.deliver(event)
        case .unknown:
            break
        }
    }

    /// The link died: a drop under a live session, which the host usually
    /// lets resume; a refusal while it was coming up.
    nonisolated func linkClosed() {
        Task { @MainActor in self.linkEvent(.controlLost) }
    }

    private func linkEvent(_ event: MoonlightSessionEvent) {
        let effects = apply(event)
        if !effects.isEmpty {
            effectsRunner?(effects)
        }
    }

    private func startTicking(_ session: MoonlightLiveSession) {
        ticker?.cancel()
        ticker = Self.makeTickTimer(queue: tickQueue, intervalMs: Self.tickIntervalMs, session: session)
    }

    private nonisolated static func makeTickTimer(
        queue: DispatchQueue,
        intervalMs: Int,
        session: MoonlightLiveSession
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(5)
        )
        timer.setEventHandler { session.tick() }
        timer.resume()
        return timer
    }
}

private final class HdrHandlerBox: Sendable {
    let handle: @Sendable (Bool, MoonlightHdrMetadata?) -> Void

    init(_ handle: @escaping @Sendable (Bool, MoonlightHdrMetadata?) -> Void) {
        self.handle = handle
    }
}

private final class LiveSessionBox: Sendable {
    let session: MoonlightLiveSession

    init(_ session: MoonlightLiveSession) {
        self.session = session
    }
}

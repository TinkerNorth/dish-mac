// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The IO-thread halves of controller audio: the two down lanes decoded off
// the receive thread into lock-free SPSC rings the device reads, and the
// microphone's samples pushed into a lock-free SPSC ring off the device
// thread into the encoder. `ControllerAudioEngine` owns one of each per bound
// controller.

import DishCore
import Foundation

/// Preallocated lock-free bounded MPSC ring carrying inbound Opus packets from
/// `ThreadRole.receive` (or concurrent producers) to `ThreadRole.audioDecode`
/// using raw pointer storage (zero Swift Array exclusivity/CoW races, zero
/// per-packet GCD closure allocations).
final class LanePacketRing: @unchecked Sendable {
    private static let capacity = 16
    private static let mask = capacity - 1

    private let lanes: UnsafeMutablePointer<LanePlayout.Lane>
    private let frames: UnsafeMutablePointer<AudioFrame?>
    private let sequences: UnsafeMutablePointer<Int64>
    private let readPos = AtomicWord.allocatePadded(0)
    private let writePos = AtomicWord.allocatePadded(0)

    init() {
        lanes = UnsafeMutablePointer<LanePlayout.Lane>.allocate(capacity: Self.capacity)
        lanes.initialize(repeating: .speaker, count: Self.capacity)
        frames = UnsafeMutablePointer<AudioFrame?>.allocate(capacity: Self.capacity)
        frames.initialize(repeating: nil, count: Self.capacity)
        sequences = UnsafeMutablePointer<Int64>.allocate(capacity: Self.capacity)
        for idx in 0 ..< Self.capacity {
            sequences.advanced(by: idx).initialize(to: Int64(idx))
        }
    }

    deinit {
        drainOnConsumer()
        lanes.deinitialize(count: Self.capacity)
        lanes.deallocate()
        frames.deinitialize(count: Self.capacity)
        frames.deallocate()
        sequences.deinitialize(count: Self.capacity)
        sequences.deallocate()
        readPos.deallocatePadded()
        writePos.deallocatePadded()
    }

    func push(_ lane: LanePlayout.Lane, _ frame: AudioFrame) -> Bool {
        var pos = writePos.loadRelaxed()
        while true {
            let read = readPos.load()
            if Int(pos &- read) >= LanePlayout.queueDepth {
                return false
            }
            let idx = Int(pos) & Self.mask
            let seqWord = AtomicWord(address: sequences.advanced(by: idx))
            let diff = seqWord.load() &- pos
            if diff == 0 {
                if writePos.compareExchange(expected: pos, desired: pos &+ 1) {
                    lanes.advanced(by: idx).pointee = lane
                    frames.advanced(by: idx).pointee = frame
                    seqWord.store(pos &+ 1)
                    return true
                }
                pos = writePos.loadRelaxed()
            } else if diff < 0 {
                return false
            } else {
                pos = writePos.loadRelaxed()
            }
        }
    }

    func pop() -> (LanePlayout.Lane, AudioFrame)? {
        let pos = readPos.loadRelaxed()
        let idx = Int(pos) & Self.mask
        let seqWord = AtomicWord(address: sequences.advanced(by: idx))
        guard seqWord.load() == pos &+ 1 else { return nil }
        let lane = lanes.advanced(by: idx).pointee
        let framePtr = frames.advanced(by: idx)
        let frame = framePtr.move()
        framePtr.initialize(to: nil)
        seqWord.store(pos &+ Int64(Self.capacity))
        readPos.store(pos &+ 1)
        guard let frame else { return nil }
        return (lane, frame)
    }

    func drainOnConsumer() {
        while pop() != nil {}
    }
}

/// The two down lanes: a preallocated lock-free SPSC packet ring off the
/// receive thread, decode on one serial queue through a jitter window per lane,
/// and a lock-free SPSC sample ring per lane the device's IO thread reads with
/// zero locks and zero heap allocations.
final class LanePlayout: @unchecked Sendable {
    enum Lane: CaseIterable {
        case speaker
        case haptic
    }

    struct Counters: Equatable {
        var played = 0
        var concealed = 0
    }

    private let queue = ThreadRole.audioDecode.queue(label: "dish.audio.decode", qos: .userInteractive)
    private let packetRing = LanePacketRing()
    private let wakeSource: DispatchSourceUserDataOr
    private let speakerRing = WindowRing(channels: 2)
    private let hapticRing = WindowRing(channels: 2)
    private let speakerEnabled = AtomicBool(false)
    private let hapticEnabled = AtomicBool(false)
    private let speakerPlayed = AtomicInt(0)
    private let speakerConcealed = AtomicInt(0)
    private let hapticPlayed = AtomicInt(0)
    private let hapticConcealed = AtomicInt(0)
    private let restartGen = AtomicInt(0)

    /// Owned solely by `queue` (`dish.audio.decode`).
    private var seenRestartGen = 0
    private var speakerWindow = AudioJitterWindow()
    private var hapticWindow = AudioJitterWindow()
    private var speakerDecoder: OpusDecoder?
    private var hapticDecoder: OpusDecoder?

    /// Frames queued but not yet decoded; the newest are dropped past this
    /// depth (160 ms), as dish-android does.
    static let queueDepth = 8

    init() {
        wakeSource = DispatchSource.makeUserDataOrSource(queue: queue)
        wakeSource.setEventHandler { [weak self] in
            self?.drainPackets()
        }
        wakeSource.resume()
    }

    deinit {
        wakeSource.cancel()
    }

    func setLanes(speaker: Bool, haptic: Bool) {
        speakerEnabled.set(speaker)
        hapticEnabled.set(haptic)
    }

    /// Receive thread: push into the preallocated SPSC packet ring and coalesce
    /// a non-blocking wake to the decode queue. Zero locks, zero closure allocs.
    func enqueue(_ lane: Lane, _ frame: AudioFrame) {
        guard packetRing.push(lane, frame) else { return }
        wakeSource.or(data: 1)
    }

    private func drainPackets() {
        while let (lane, frame) = packetRing.pop() {
            decode(lane, frame)
        }
    }

    private func decode(_ lane: Lane, _ frame: AudioFrame) {
        syncRestartGeneration()
        guard isEnabled(lane) else { return }
        switch lane {
        case .speaker:
            decodeSpeaker(frame)
        case .haptic:
            decodeHaptic(frame)
        }
    }

    private func syncRestartGeneration() {
        let current = restartGen.get()
        guard current != seenRestartGen else { return }
        seenRestartGen = current
        speakerWindow = AudioJitterWindow()
        hapticWindow = AudioJitterWindow()
        speakerDecoder = nil
        hapticDecoder = nil
    }

    private func decodeSpeaker(_ frame: AudioFrame) {
        let decoder = speakerDecoder ?? OpusDecoder(channels: 2)
        speakerDecoder = decoder
        guard let decoder else { return }
        speakerWindow.push(frame) { event in
            switch event {
            case let .packet(opus):
                decoder.decode(opus) { speakerRing.write($0) }
                _ = speakerPlayed.incrementAndGet()
            case .gap:
                decoder.decode(nil) { speakerRing.write($0) }
                _ = speakerConcealed.incrementAndGet()
            case .late:
                break
            }
        }
    }

    private func decodeHaptic(_ frame: AudioFrame) {
        let decoder = hapticDecoder ?? OpusDecoder(channels: 2)
        hapticDecoder = decoder
        guard let decoder else { return }
        hapticWindow.push(frame) { event in
            switch event {
            case let .packet(opus):
                decoder.decode(opus) { hapticRing.write($0) }
                _ = hapticPlayed.incrementAndGet()
            case .gap:
                decoder.decode(nil) { hapticRing.write($0) }
                _ = hapticConcealed.incrementAndGet()
            case .late:
                break
            }
        }
    }

    private func isEnabled(_ lane: Lane) -> Bool {
        switch lane {
        case .speaker: speakerEnabled.get()
        case .haptic: hapticEnabled.get()
        }
    }

    private func ring(for lane: Lane) -> WindowRing {
        switch lane {
        case .speaker: speakerRing
        case .haptic: hapticRing
        }
    }

    /// Core Audio RT IO thread: the speaker lane on channels 1 and 2, the
    /// haptics lanes on 3 and 4 when the device has them. Zero locks and zero
    /// heap allocations.
    func render(into buffer: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        buffer.update(repeating: 0, count: frames * channels)
        speakerRing.readInterleaved(into: buffer, frames: frames, destChannels: channels, channelOffset: 0)
        guard channels >= 4 else { return }
        hapticRing.readInterleaved(into: buffer, frames: frames, destChannels: channels, channelOffset: 2)
    }

    func counters(_ lane: Lane) -> Counters {
        switch lane {
        case .speaker:
            Counters(played: speakerPlayed.get(), concealed: speakerConcealed.get())
        case .haptic:
            Counters(played: hapticPlayed.get(), concealed: hapticConcealed.get())
        }
    }

    func queuedWindows(_ lane: Lane) -> Int {
        ring(for: lane).queuedWindows
    }

    /// One locally made window (the inspector's tone) straight into a lane's
    /// ring, behind whatever the wire queued.
    func enqueueLocal(_ lane: Lane, _ pcm: [Float]) {
        let target = ring(for: lane)
        queue.async { target.write(pcm) }
    }

    /// A fresh pad on the satellite's side (a slot plugged again, or a new
    /// session) starts its lanes' sequence numbers over, so the windows and
    /// decoders reset on the decode queue and both rings discard stale audio.
    func restart() {
        _ = restartGen.incrementAndGet()
        speakerRing.clear()
        hapticRing.clear()
    }

    /// Stops decoding and discards queued audio; called after the output unit
    /// has stopped so resetting ring positions is race-free.
    func clear() {
        speakerEnabled.set(false)
        hapticEnabled.set(false)
        _ = restartGen.incrementAndGet()
        speakerRing.clear()
        hapticRing.clear()
        queue.sync {
            packetRing.drainOnConsumer()
            syncRestartGeneration()
            speakerRing.resetWhileStopped()
            hapticRing.resetWhileStopped()
        }
    }
}

/// Lock-free mic transport route published directly into `MicCapture.sinksMail`
/// whenever the connection's live `SatelliteClient` changes, eliminating
/// `TrackedLock("connection.client")` on `ThreadRole.audioCapture`.
struct MicTransportSink: Sendable {
    let client: SatelliteClient
    let controllerIndex: UInt8
    let micSeq: AtomicInt

    func send(_ opus: Data) {
        let seq = UInt16(truncatingIfNeeded: micSeq.incrementAndGet() - 1)
        client.sendMicAudio(AudioFrame(controllerIndex: controllerIndex, seq: seq, opus: opus))
    }
}

private struct MicSinks {
    var transport: MicTransportSink?
    var onWindow: (@Sendable (Data) -> Void)?
    var onLevel: (@Sendable (MicLevel) -> Void)?
}

private final class MicSinksBox: Sendable {
    let sinks: MicSinks

    init(_ sinks: MicSinks) {
        self.sinks = sinks
    }
}

/// The microphone: samples from the Core Audio RT input thread enter a
/// preallocated lock-free SPSC ring and coalesce a non-blocking wake signal to
/// the capture queue. Zero locks and zero heap allocations on the IO thread,
/// and zero locks on `ThreadRole.audioCapture` when delivering to `SatelliteClient`.
final class MicCapture: @unchecked Sendable {
    private let queue = ThreadRole.audioCapture.queue(label: "dish.audio.capture", qos: .userInteractive)
    private let ring = MicSampleRing()
    private let wakeSource: DispatchSourceUserDataOr
    private let delivering = AtomicBool(false)
    private let metering = AtomicBool(false)
    private let sentCount = AtomicInt(0)
    private let sinks = TrackedLock(MicSinks(), "audio.micSinks")
    private let sinksMail = Mailbox<MicSinksBox>()

    /// Owned solely by `queue` (`dish.audio.capture`).
    private var decodeWindow = [Float](repeating: 0, count: AudioWire.samplesPerChannel)
    private var consumerSinks = MicSinks()
    private var encoder: OpusEncoder?

    init() {
        wakeSource = DispatchSource.makeUserDataOrSource(queue: queue)
        wakeSource.setEventHandler { [weak self] in
            self?.drain()
        }
        wakeSource.resume()
    }

    deinit {
        wakeSource.cancel()
    }

    var sent: Int {
        sentCount.get()
    }

    var onWindow: (@Sendable (Data) -> Void)? {
        get { sinks.withLock { $0.onWindow } }
        set { updateSinks { $0.onWindow = newValue } }
    }

    var onLevel: (@Sendable (MicLevel) -> Void)? {
        get { sinks.withLock { $0.onLevel } }
        set { updateSinks { $0.onLevel = newValue } }
    }

    /// Publish a resolved live `SatelliteClient` directly into the lock-free
    /// `sinksMail` so `.audioCapture` sends without touching `ClientRef`.
    func setTransportSink(_ sink: MicTransportSink?) {
        updateSinks { $0.transport = sink }
    }

    private func updateSinks(_ edit: (inout MicSinks) -> Void) {
        sinks.withLock { current in
            edit(&current)
            sinksMail.post(MicSinksBox(current))
        }
    }

    func setDelivering(_ on: Bool) {
        delivering.set(on)
    }

    func setMetering(_ on: Bool) {
        metering.set(on)
    }

    /// Core Audio RT input thread: copy into the SPSC ring and coalesce a
    /// non-blocking wake when at least one 20 ms window is ready.
    func push(_ buffer: UnsafePointer<Float>, frames: Int) {
        guard delivering.get() || metering.get() else { return }
        let queued = ring.push(buffer, frames: frames)
        if queued >= AudioWire.samplesPerChannel {
            wakeSource.or(data: 1)
        }
    }

    /// Capture queue: drain every complete window from the ring.
    private func drain() {
        if let fresh = sinksMail.take() {
            consumerSinks = fresh.sinks
        }
        while ring.popWindow(into: &decodeWindow) {
            handle(decodeWindow)
        }
    }

    private func handle(_ samples: [Float]) {
        if metering.get() {
            consumerSinks.onLevel?(MicLevel.of(samples))
        }
        if delivering.get() {
            encodeAndSend(samples)
        }
    }

    private func encodeAndSend(_ samples: [Float]) {
        let encoder = encoder ?? OpusEncoder(channels: AudioWire.micChannels, bitrate: AudioWire.micBitrate)
        self.encoder = encoder
        guard let opus = encoder?.encode(samples) else { return }
        _ = sentCount.incrementAndGet()
        if let transport = consumerSinks.transport {
            transport.send(opus)
        } else {
            consumerSinks.onWindow?(opus)
        }
    }
}

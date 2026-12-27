// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 5 ms PC sound player: preallocated lock-free SPSC packet ring from
// `mediaReceive` onto `ThreadRole.screenAudio` (zero per-packet GCD closures),
// REDUNDANT single-packet recovery, bounded silence concealment, async AudioUnit
// lifecycle off `mediaReceive`, and headphone-unplug route monitoring.

import DishCore
import Foundation

/// Preallocated lock-free SPSC ring carrying decoded `ScreenAudioPacket`s from
/// `ThreadRole.mediaReceive` to `ThreadRole.screenAudio` using raw pointer
/// storage (zero Swift Array exclusivity/CoW races).
final class ScreenAudioPacketRing: @unchecked Sendable {
    private static let capacity = 64
    private static let mask = capacity - 1

    private let storage: UnsafeMutablePointer<ScreenAudioPacket?>
    private let readPos = AtomicWord.allocate(0)
    private let writePos = AtomicWord.allocate(0)

    init() {
        storage = UnsafeMutablePointer<ScreenAudioPacket?>.allocate(capacity: Self.capacity)
        storage.initialize(repeating: nil, count: Self.capacity)
    }

    deinit {
        drainOnConsumer()
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
        readPos.deallocate()
        writePos.deallocate()
    }

    func push(_ packet: ScreenAudioPacket) -> Bool {
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        guard Int(written &- read) < ScreenAudioPlayer.maxQueuedPackets else { return false }
        storage.advanced(by: Int(written) & Self.mask).pointee = packet
        writePos.store(written &+ 1)
        return true
    }

    func pop() -> ScreenAudioPacket? {
        let read = readPos.loadRelaxed()
        let written = writePos.load()
        guard read < written else { return nil }
        let slotPtr = storage.advanced(by: Int(read) & Self.mask)
        let packet = slotPtr.move()
        slotPtr.initialize(to: nil)
        readPos.store(read &+ 1)
        return packet
    }

    func drainOnConsumer() {
        while pop() != nil {}
    }
}

/// Plays protocol-6 48 kHz stereo 5 ms Opus packets to the Mac's default audio output.
final class ScreenAudioPlayer: @unchecked Sendable {

    static let maxQueuedPackets = 32
    static let maxConcealedGapPackets = 4

    struct Counters: Equatable, Sendable {
        var decoded: Int
        var redundantRecovered: Int
        var concealed: Int
        var underruns: Int
    }

    private let decodeQueue = ThreadRole.screenAudio.queue(label: "dish.screen.audioDecode", qos: .userInteractive)
    private let decodeQueueKey = DispatchSpecificKey<UInt8>()
    private let lifecycleQueue = DispatchQueue(label: "dish.screen.audioLifecycle", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lifecycleQueueKey = DispatchSpecificKey<UInt8>()
    private let packetRing = ScreenAudioPacketRing()
    private let wakeSource: DispatchSourceUserDataOr
    private let ring: ScreenAudioRing
    private let channels: Int
    private let outputFactory: ScreenAudioOutputFactory?
    private let routeMonitor: any ScreenOutputRouteMonitoring

    private let active = AtomicBool(false)
    private let desiredActive = AtomicBool(false)
    private let resetGen = AtomicInt(0)
    private let decodedCount = AtomicInt(0)
    private let redundantCount = AtomicInt(0)
    private let concealedCount = AtomicInt(0)

    /// Owned exclusively by `lifecycleQueue`.
    private var outputPort: (any ScreenAudioOutputPort)?
    // Owned exclusively by `decodeQueue`.
    private var seenResetGen = 0
    private var decoder: ScreenOpusDecoder?
    private var lastSeq: UInt32?

    init(
        channels: Int = ScreenMediaConstants.audioChannels,
        outputFactory: ScreenAudioOutputFactory? = nil,
        routeMonitor: any ScreenOutputRouteMonitoring = ScreenOutputRouteMonitor()
    ) {
        let validChannels = (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
        self.channels = validChannels
        ring = ScreenAudioRing(channels: validChannels)
        self.outputFactory = outputFactory
        self.routeMonitor = routeMonitor
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
        lifecycleQueue.setSpecific(key: lifecycleQueueKey, value: 1)
        wakeSource = DispatchSource.makeUserDataOrSource(queue: decodeQueue)
        wakeSource.setEventHandler { [weak self] in
            self?.drainOnDecodeQueue()
        }
        wakeSource.resume()
    }

    deinit {
        wakeSource.cancel()
        stop()
    }

    var isRunning: Bool {
        active.get()
    }

    var counters: Counters {
        Counters(
            decoded: decodedCount.get(),
            redundantRecovered: redundantCount.get(),
            concealed: concealedCount.get(),
            underruns: ring.underruns
        )
    }

    /// Start the DefaultOutput AudioUnit and CoreAudio output-route monitor synchronously
    /// (for initial session start on cold callers and tests).
    @discardableResult
    func start(onOutputLost: @escaping @Sendable () -> Void) -> Bool {
        desiredActive.set(true)
        return runOnLifecycleSync {
            startOnLifecycleQueue(onOutputLost: onOutputLost)
        }
    }

    /// Non-blocking start for live track switches on `ThreadRole.mediaReceive`.
    /// Never takes locks or waits on CoreAudio from the media loop.
    func startAsync(onOutputLost: @escaping @Sendable () -> Void) {
        desiredActive.set(true)
        lifecycleQueue.async { [weak self] in
            guard let self, desiredActive.get() else { return }
            _ = startOnLifecycleQueue(onOutputLost: onOutputLost)
        }
    }

    /// Stop playback, detach route listeners, and reset decode state synchronously
    /// (for session shutdown on cold callers and `deinit`).
    func stop() {
        desiredActive.set(false)
        active.set(false)
        ring.clear()
        _ = resetGen.incrementAndGet()
        runOnLifecycleSync {
            stopOnLifecycleQueue()
        }
    }

    /// Non-blocking stop for live track switches on `ThreadRole.mediaReceive`.
    /// Runs full synchronous decode-queue reset on the serial `lifecycleQueue` so
    /// any subsequent `startAsync()` cannot race with `ring.resetWhileStopped()`.
    func stopAsync() {
        desiredActive.set(false)
        active.set(false)
        ring.clear()
        _ = resetGen.incrementAndGet()
        lifecycleQueue.async { [weak self] in
            self?.stopOnLifecycleQueue()
        }
    }

    /// Lock-free, zero-closure producer entry point called from `ThreadRole.mediaReceive`.
    func enqueue(_ packet: ScreenAudioPacket) {
        guard active.get(), packetRing.push(packet) else { return }
        wakeSource.or(data: 1)
    }

    /// Flush buffered audio on stream restart while keeping the output unit alive.
    func resetStreamState() {
        ring.clear()
        _ = resetGen.incrementAndGet()
        wakeSource.or(data: 1)
    }

    // MARK: - Lifecycle queue (`dish.screen.audioLifecycle`)

    private func runOnLifecycleSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: lifecycleQueueKey) != nil {
            return body()
        }
        return lifecycleQueue.sync(execute: body)
    }

    private func startOnLifecycleQueue(onOutputLost: @escaping @Sendable () -> Void) -> Bool {
        if outputPort != nil {
            active.set(true)
            return true
        }
        let ring = ring
        let channelCount = channels
        let port: (any ScreenAudioOutputPort)? = if let outputFactory {
            outputFactory { buffer, frames in
                ring.read(into: buffer, count: frames * channelCount)
            }
        } else {
            ScreenAudioOutputUnit(ring: ring)
        }
        guard let port, port.start() else { return false }
        outputPort = port
        active.set(true)
        routeMonitor.start { [weak self] in
            guard let self, active.get() else { return }
            onOutputLost()
        }
        return true
    }

    private func stopOnLifecycleQueue() {
        routeMonitor.stop()
        outputPort?.stop()
        outputPort = nil
        let resetDecoder: @Sendable () -> Void = { [self] in
            packetRing.drainOnConsumer()
            decoder = nil
            lastSeq = nil
            seenResetGen = resetGen.get()
            ring.resetWhileStopped()
        }
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            resetDecoder()
        } else {
            decodeQueue.sync(execute: resetDecoder)
        }
    }

    // MARK: - Decode queue (`ThreadRole.screenAudio`)

    private func drainOnDecodeQueue() {
        let currentGen = resetGen.get()
        if currentGen != seenResetGen {
            seenResetGen = currentGen
            decoder = nil
            lastSeq = nil
        }
        while let packet = packetRing.pop() {
            guard active.get() else { continue }
            decodeOnQueue(packet)
        }
    }

    private func decodeOnQueue(_ packet: ScreenAudioPacket) {
        let codec = decoder ?? ScreenOpusDecoder(channels: channels)
        decoder = codec
        guard let codec else { return }
        let isPcm16 = packet.flags.contains(.pcm16)

        if let prev = lastSeq {
            let delta = Int32(bitPattern: packet.seq &- prev)
            if delta <= 0 {
                return
            }
            if delta == 2, packet.flags.contains(.redundant), let prevPayload = packet.previous, !prevPayload.isEmpty {
                codec.decode(prevPayload, isPcm16: isPcm16) { ring.write($0) }
                _ = redundantCount.incrementAndGet()
            } else if delta > 1 {
                let missing = min(Int(delta - 1), Self.maxConcealedGapPackets)
                for _ in 0 ..< missing {
                    codec.emitSilence { ring.write($0) }
                    _ = concealedCount.incrementAndGet()
                }
            }
        }
        lastSeq = packet.seq
        codec.decode(packet.primary, isPcm16: isPcm16) { ring.write($0) }
        _ = decodedCount.incrementAndGet()
    }
}

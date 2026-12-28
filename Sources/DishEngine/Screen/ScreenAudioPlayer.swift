// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 5 ms PC sound player: preallocated lock-free SPSC packet ring from
// `mediaReceive` onto `ThreadRole.screenAudio` (zero per-packet GCD closures),
// REDUNDANT single-packet recovery, bounded silence concealment, async AudioUnit
// lifecycle off `mediaReceive`, and headphone-unplug route monitoring.

import DishCore
import Foundation

/// Preallocated fixed-byte slot inside `ScreenAudioPacketRing` so hot-path
/// producers (`mediaReceive`) hand off Opus/PCM16 packets with ZERO heap allocs.
struct ScreenAudioRawSlot {
    var flagsRaw: UInt8 = 0
    var seq: UInt32 = 0
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var primaryCount = 0
    var previousCount = 0
}

/// Preallocated lock-free SPSC ring carrying audio packets from
/// `ThreadRole.mediaReceive` to `ThreadRole.screenAudio` using raw pointer
/// storage and 128-byte cache-line-padded cursors (zero Swift Array exclusivity
/// checks and zero steady-state `Data` allocations).
final class ScreenAudioPacketRing: @unchecked Sendable {
    private static let capacity = 64
    private static let mask = capacity - 1
    static let maxQueuedPackets = 32
    static let maxPayloadBytes = 2048

    private let meta: UnsafeMutablePointer<ScreenAudioRawSlot>
    private let primaryPool: UnsafeMutablePointer<UInt8>
    private let previousPool: UnsafeMutablePointer<UInt8>
    private let readPos = AtomicWord.allocatePadded(0)
    private let writePos = AtomicWord.allocatePadded(0)

    init() {
        meta = UnsafeMutablePointer<ScreenAudioRawSlot>.allocate(capacity: Self.capacity)
        meta.initialize(repeating: ScreenAudioRawSlot(), count: Self.capacity)
        primaryPool = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.capacity * Self.maxPayloadBytes)
        previousPool = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.capacity * Self.maxPayloadBytes)
    }

    deinit {
        meta.deinitialize(count: Self.capacity)
        meta.deallocate()
        primaryPool.deallocate()
        previousPool.deallocate()
        readPos.deallocatePadded()
        writePos.deallocatePadded()
    }

    func push(_ packet: ScreenAudioPacket) -> Bool {
        packet.primary.withUnsafeBytes { primaryRaw in
            if let prev = packet.previous {
                prev.withUnsafeBytes { prevRaw in
                    pushRaw(
                        flags: packet.flags,
                        seq: packet.seq,
                        sendTimeUs: packet.sendTimeUs,
                        captureAgeUs: packet.captureAgeUs,
                        primary: primaryRaw,
                        previous: prevRaw
                    )
                }
            } else {
                pushRaw(
                    flags: packet.flags,
                    seq: packet.seq,
                    sendTimeUs: packet.sendTimeUs,
                    captureAgeUs: packet.captureAgeUs,
                    primary: primaryRaw,
                    previous: nil
                )
            }
        }
    }

    func pushRaw(
        flags: ScreenAudioFlags,
        seq: UInt32,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer? = nil
    ) -> Bool {
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        guard Int(written &- read) < Self.maxQueuedPackets else { return false }
        let idx = Int(written) & Self.mask
        let primaryLen = min(primary.count, Self.maxPayloadBytes)
        if primaryLen > 0, let src = primary.baseAddress?.assumingMemoryBound(to: UInt8.self) {
            primaryPool.advanced(by: idx * Self.maxPayloadBytes).update(from: src, count: primaryLen)
        }
        let prevLen: Int
        if let previous, !previous.isEmpty, let src = previous.baseAddress?.assumingMemoryBound(to: UInt8.self) {
            prevLen = min(previous.count, Self.maxPayloadBytes)
            previousPool.advanced(by: idx * Self.maxPayloadBytes).update(from: src, count: prevLen)
        } else {
            prevLen = 0
        }
        meta.advanced(by: idx).pointee = ScreenAudioRawSlot(
            flagsRaw: flags.rawValue,
            seq: seq,
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            primaryCount: primaryLen,
            previousCount: prevLen
        )
        writePos.store(written &+ 1)
        return true
    }

    func popInPlace(
        _ body: (ScreenAudioRawSlot, UnsafeRawPointer, UnsafeRawPointer) -> Void
    ) -> Bool {
        let read = readPos.loadRelaxed()
        let written = writePos.load()
        guard read < written else { return false }
        let idx = Int(read) & Self.mask
        let slot = meta.advanced(by: idx).pointee
        let primaryPtr = UnsafeRawPointer(primaryPool.advanced(by: idx * Self.maxPayloadBytes))
        let previousPtr = UnsafeRawPointer(previousPool.advanced(by: idx * Self.maxPayloadBytes))
        body(slot, primaryPtr, previousPtr)
        readPos.store(read &+ 1)
        return true
    }

    func drainOnConsumer() {
        let written = writePos.load()
        readPos.store(written)
    }
}

/// Lock-free live audio output health reported to the Satellite Audio stream popover.
package struct ScreenAudioHealthSnapshot: Equatable, Sendable {
    package var isPlaying: Bool
    package var channels: Int
    package var queuedFrames: Int
    package var targetFrames: Int
    package var underruns: Int
    package var locallyMuted: Bool

    package init(
        isPlaying: Bool = false,
        channels: Int = ScreenMediaConstants.audioChannels,
        queuedFrames: Int = 0,
        targetFrames: Int = ScreenMediaConstants.audioFrameSamples * 2,
        underruns: Int = 0,
        locallyMuted: Bool = false
    ) {
        self.isPlaying = isPlaying
        self.channels = channels
        self.queuedFrames = queuedFrames
        self.targetFrames = targetFrames
        self.underruns = underruns
        self.locallyMuted = locallyMuted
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
    let channels: Int
    private let outputFactory: ScreenAudioOutputFactory?
    private let routeMonitor: any ScreenOutputRouteMonitoring

    private let active = AtomicBool(false)
    private let desiredActive = AtomicBool(false)
    private let localMutedFlag = AtomicBool(false)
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

    var isLocallyMuted: Bool {
        localMutedFlag.get()
    }

    func setLocalMuted(_ muted: Bool) {
        localMutedFlag.set(muted)
        if muted {
            ring.clear()
        }
    }

    func healthSnapshot() -> ScreenAudioHealthSnapshot {
        let ch = max(1, channels)
        return ScreenAudioHealthSnapshot(
            isPlaying: active.get(),
            channels: ch,
            queuedFrames: ring.queuedSamples / ch,
            targetFrames: ScreenMediaConstants.audioFrameSamples * 2,
            underruns: ring.underruns,
            locallyMuted: localMutedFlag.get()
        )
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

    /// Lock-free, zero-allocation producer entry point called from `ThreadRole.mediaReceive`.
    func enqueue(_ packet: ScreenAudioPacket) {
        guard active.get(), packetRing.push(packet) else { return }
        wakeSource.or(data: 1)
    }

    /// Zero-`Data` producer entry point copying directly into the preallocated SPSC ring slot.
    func enqueueRaw(
        flags: ScreenAudioFlags = [],
        seq: UInt32,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32 = 0,
        primary: UnsafeRawBufferPointer,
        previous: UnsafeRawBufferPointer? = nil
    ) {
        guard active.get(),
              packetRing.pushRaw(
                  flags: flags,
                  seq: seq,
                  sendTimeUs: sendTimeUs,
                  captureAgeUs: captureAgeUs,
                  primary: primary,
                  previous: previous
              ) else { return }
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
        // Non-escaping inline closure so `deinit` -> `stop()` NEVER captures `[self]`
        // into an escaping closure (avoiding Swift object-resurrection abort).
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            resetDecoderStateOnDecodeQueue()
        } else {
            decodeQueue.sync {
                resetDecoderStateOnDecodeQueue()
            }
        }
    }

    private func resetDecoderStateOnDecodeQueue() {
        packetRing.drainOnConsumer()
        decoder = nil
        lastSeq = nil
        seenResetGen = resetGen.get()
        ring.resetWhileStopped()
    }

    // MARK: - Decode queue (`ThreadRole.screenAudio`)

    private func drainOnDecodeQueue() {
        let currentGen = resetGen.get()
        if currentGen != seenResetGen {
            seenResetGen = currentGen
            decoder = nil
            lastSeq = nil
        }
        while packetRing.popInPlace({ slot, primaryPtr, previousPtr in
            guard active.get() else { return }
            decodeRawOnQueue(slot: slot, primaryPtr: primaryPtr, previousPtr: previousPtr)
        }) {}
    }

    private func decodeRawOnQueue(
        slot: ScreenAudioRawSlot,
        primaryPtr: UnsafeRawPointer,
        previousPtr: UnsafeRawPointer
    ) {
        let codec = decoder ?? ScreenOpusDecoder(channels: channels)
        decoder = codec
        guard let codec else { return }
        let flags = ScreenAudioFlags(rawValue: slot.flagsRaw)
        let isPcm16 = flags.contains(.pcm16)

        let muted = localMutedFlag.get()
        if let prev = lastSeq {
            let delta = Int32(bitPattern: slot.seq &- prev)
            if delta <= 0 {
                return
            }
            if delta == 2, flags.contains(.redundant), slot.previousCount > 0 {
                codec.decodeRaw(bytes: previousPtr, count: slot.previousCount, isPcm16: isPcm16) { pcm in
                    if muted {
                        codec.emitSilence { ring.write($0) }
                    } else {
                        ring.write(pcm)
                    }
                }
                _ = redundantCount.incrementAndGet()
            } else if delta > 1 {
                let missing = min(Int(delta - 1), Self.maxConcealedGapPackets)
                for _ in 0 ..< missing {
                    codec.emitSilence { ring.write($0) }
                    _ = concealedCount.incrementAndGet()
                }
            }
        }
        lastSeq = slot.seq
        codec.decodeRaw(bytes: primaryPtr, count: slot.primaryCount, isPcm16: isPcm16) { pcm in
            if muted {
                codec.emitSilence { ring.write($0) }
            } else {
                ring.write(pcm)
            }
        }
        _ = decodedCount.incrementAndGet()
    }
}

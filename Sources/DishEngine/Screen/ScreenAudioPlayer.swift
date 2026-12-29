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
    static let maxPayloadBytes = 4096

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
    package var outputChannels: Int
    package var queuedFrames: Int
    package var targetFrames: Int
    package var underruns: Int
    package var locallyMuted: Bool
    package var isPcm16: Bool

    package init(
        isPlaying: Bool = false,
        channels: Int = ScreenMediaConstants.audioChannels,
        outputChannels: Int = ScreenMediaConstants.audioChannels,
        queuedFrames: Int = 0,
        targetFrames: Int = ScreenMediaConstants.audioFrameSamples * 2,
        underruns: Int = 0,
        locallyMuted: Bool = false,
        isPcm16: Bool = false
    ) {
        self.isPlaying = isPlaying
        self.channels = channels
        self.outputChannels = outputChannels
        self.queuedFrames = queuedFrames
        self.targetFrames = targetFrames
        self.underruns = underruns
        self.locallyMuted = locallyMuted
        self.isPcm16 = isPcm16
    }
}

/// Inline value container for `ScreenAudioPlayer`'s lock-free atomic flags,
/// channel words, and decode counters (zero extra locks or heap objects).
struct ScreenAudioAtomics: Sendable {
    let active = AtomicBool(false)
    let desiredActive = AtomicBool(false)
    let localMutedFlag = AtomicBool(false)
    let activePcm16Flag = AtomicBool(false)
    let desiredInputChannelsWord: AtomicWord
    let activeInputChannelsWord: AtomicWord
    let activeOutputChannelsWord: AtomicWord
    let resetGen = AtomicInt(0)
    let decodedCount = AtomicInt(0)
    let redundantCount = AtomicInt(0)
    let concealedCount = AtomicInt(0)

    init(initialChannels: Int, outputChannels: Int) {
        desiredInputChannelsWord = AtomicWord.allocate(Int64(initialChannels))
        activeInputChannelsWord = AtomicWord.allocate(Int64(initialChannels))
        activeOutputChannelsWord = AtomicWord.allocate(Int64(outputChannels))
    }

    func deallocate() {
        desiredInputChannelsWord.deallocate()
        activeInputChannelsWord.deallocate()
        activeOutputChannelsWord.deallocate()
    }
}

/// Plays protocol-6/7/8 48 kHz 5 ms Opus/PCM16 packets to the Mac's default audio output.
final class ScreenAudioPlayer: @unchecked Sendable {

    static let maxQueuedPackets = 32
    static let maxConcealedGapPackets = 4

    /// Single shared serial HAL lifecycle queue across all instances (`AUD-10`).
    private static let sharedLifecycleQueueKey = DispatchSpecificKey<UInt8>()
    private static let sharedLifecycleQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "dish.screen.audioLifecycle", qos: .userInitiated, autoreleaseFrequency: .workItem)
        queue.setSpecific(key: sharedLifecycleQueueKey, value: 1)
        return queue
    }()

    struct Counters: Equatable, Sendable {
        var decoded: Int
        var redundantRecovered: Int
        var concealed: Int
        var underruns: Int
    }

    let decodeQueue = ThreadRole.screenAudio.queue(label: "dish.screen.audioDecode", qos: .userInteractive)
    private let decodeQueueKey = DispatchSpecificKey<UInt8>()
    let packetRing = ScreenAudioPacketRing()
    private let wakeSource: DispatchSourceUserDataOr
    let primaryRing: ScreenAudioRing
    let fallbackStereoRing: ScreenAudioRing?
    private let usingFallbackStereoRing = AtomicBool(false)
    let channels: Int
    private let outputFactory: ScreenAudioOutputFactory?
    private let routeMonitor: any ScreenOutputRouteMonitoring

    /// Active immutable output ring selected lock-free.
    var ring: ScreenAudioRing { usingFallbackStereoRing.get() ? (fallbackStereoRing ?? primaryRing) : primaryRing }

    let atomics: ScreenAudioAtomics
    var active: AtomicBool { atomics.active }
    var activePcm16Flag: AtomicBool { atomics.activePcm16Flag }
    var desiredInputChannelsWord: AtomicWord { atomics.desiredInputChannelsWord }
    var activeInputChannelsWord: AtomicWord { atomics.activeInputChannelsWord }
    var resetGen: AtomicInt { atomics.resetGen }
    var decodedCount: AtomicInt { atomics.decodedCount }
    var redundantCount: AtomicInt { atomics.redundantCount }
    var concealedCount: AtomicInt { atomics.concealedCount }

    /// Owned exclusively by `sharedLifecycleQueue`.
    private var outputPort: (any ScreenAudioOutputPort)?
    // Owned exclusively by `decodeQueue`.
    var seenResetGen = 0
    var activeDecodeChannels: Int
    let decoderBank = ScreenOpusDecoderBank()
    var downmixScratch: [Float]
    var lastSeq: UInt32?

    init(
        channels: Int = ScreenMediaConstants.audioChannels,
        outputFactory: ScreenAudioOutputFactory? = nil,
        routeMonitor: any ScreenOutputRouteMonitoring = ScreenOutputRouteMonitor(),
        probedHardwareChannels: Int? = nil
    ) {
        let validChannels = Self.normalizeChannels(channels)
        let probedOut = Self.resolveOutputRingChannels(
            initialChannels: validChannels,
            hasCustomFactory: outputFactory != nil,
            probedHardwareChannels: probedHardwareChannels
        )
        self.channels = validChannels
        activeDecodeChannels = validChannels
        atomics = ScreenAudioAtomics(initialChannels: validChannels, outputChannels: probedOut)
        primaryRing = ScreenAudioRing(channels: probedOut)
        fallbackStereoRing = (outputFactory == nil && probedOut > ScreenMediaConstants.audioChannels)
            ? ScreenAudioRing(channels: ScreenMediaConstants.audioChannels)
            : nil
        downmixScratch = [Float](repeating: 0, count: ScreenMediaConstants.audioFrameSamples * ScreenMediaConstants.maxAudioChannels)
        self.outputFactory = outputFactory
        self.routeMonitor = routeMonitor
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
        wakeSource = DispatchSource.makeUserDataOrSource(queue: decodeQueue)
        wakeSource.setEventHandler { [weak self] in
            self?.drainOnDecodeQueue()
        }
        wakeSource.resume()
    }

    private static func resolveOutputRingChannels(
        initialChannels: Int,
        hasCustomFactory: Bool,
        probedHardwareChannels: Int?
    ) -> Int {
        if let probedHardwareChannels {
            return normalizeChannels(probedHardwareChannels)
        }
        if hasCustomFactory {
            return initialChannels
        }
        return normalizeChannels(ScreenAudioOutputUnit.probeMaxOutputChannels())
    }

    deinit {
        wakeSource.cancel()
        stop()
        atomics.deallocate()
    }

    static func normalizeChannels(_ channels: Int) -> Int {
        (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
    }

    var isRunning: Bool { active.get() }
    var isLocallyMuted: Bool { atomics.localMutedFlag.get() }

    /// Lock-free, zero-underrun local mute delegated to C POD `DishAudioRing` (`APP-EDGE-14`).
    func setLocalMuted(_ muted: Bool) {
        atomics.localMutedFlag.set(muted)
        primaryRing.setLocalMuted(muted)
        fallbackStereoRing?.setLocalMuted(muted)
    }

    /// Lock-free target input channel count update safe from `ThreadRole.mediaReceive`.
    func setTargetChannels(_ newChannels: Int) { atomics.desiredInputChannelsWord.store(Int64(Self.normalizeChannels(newChannels))) }

    func healthSnapshot() -> ScreenAudioHealthSnapshot {
        let inCh = max(2, Int(atomics.activeInputChannelsWord.loadRelaxed()))
        let outCh = max(2, Int(atomics.activeOutputChannelsWord.loadRelaxed()))
        return ScreenAudioHealthSnapshot(
            isPlaying: atomics.active.get(),
            channels: inCh,
            outputChannels: outCh,
            queuedFrames: ring.queuedSamples / outCh,
            targetFrames: ScreenMediaConstants.audioFrameSamples * 2,
            underruns: ring.underruns,
            locallyMuted: atomics.localMutedFlag.get(),
            isPcm16: atomics.activePcm16Flag.get()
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
        atomics.desiredActive.set(true)
        return runOnLifecycleSync {
            startOnLifecycleQueue(onOutputLost: onOutputLost)
        }
    }

    /// Non-blocking start for live track switches on `ThreadRole.mediaReceive`.
    /// Never takes locks or waits on CoreAudio from the media loop.
    func startAsync(onOutputLost: @escaping @Sendable () -> Void) {
        atomics.desiredActive.set(true)
        Self.sharedLifecycleQueue.async { [weak self] in
            guard let self, atomics.desiredActive.get() else { return }
            _ = startOnLifecycleQueue(onOutputLost: onOutputLost)
        }
    }

    /// Stop playback, detach route listeners, and reset decode state synchronously
    /// (for session shutdown on cold callers and `deinit`).
    func stop() {
        atomics.desiredActive.set(false)
        atomics.active.set(false)
        primaryRing.clear()
        fallbackStereoRing?.clear()
        _ = atomics.resetGen.incrementAndGet()
        runOnLifecycleSync {
            stopOnLifecycleQueue()
        }
    }

    /// Non-blocking stop for live track switches on `ThreadRole.mediaReceive`.
    /// Runs full reset serialized on `sharedLifecycleQueue` (`AUD-10`).
    func stopAsync() {
        atomics.desiredActive.set(false)
        atomics.active.set(false)
        primaryRing.clear()
        fallbackStereoRing?.clear()
        _ = atomics.resetGen.incrementAndGet()
        Self.sharedLifecycleQueue.async { [weak self] in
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
        primaryRing.clear()
        fallbackStereoRing?.clear()
        _ = resetGen.incrementAndGet()
        wakeSource.or(data: 1)
    }

    // MARK: - Lifecycle queue (`dish.screen.audioLifecycle`)

    private func runOnLifecycleSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: Self.sharedLifecycleQueueKey) != nil {
            return body()
        }
        return Self.sharedLifecycleQueue.sync(execute: body)
    }

    private func startOnLifecycleQueue(onOutputLost: @escaping @Sendable () -> Void) -> Bool {
        if outputPort != nil {
            atomics.active.set(true)
            return true
        }
        primaryRing.setLocalMuted(atomics.localMutedFlag.get())
        fallbackStereoRing?.setLocalMuted(atomics.localMutedFlag.get())
        guard let port = openOutputPortWithStereoFallback() else { return false }
        outputPort = port
        atomics.active.set(true)
        routeMonitor.start { [weak self] in
            guard let self, atomics.active.get() else { return }
            onOutputLost()
        }
        return true
    }

    private func openOutputPortWithStereoFallback() -> (any ScreenAudioOutputPort)? {
        if let port = makeOutputPort(for: primaryRing), port.start() {
            usingFallbackStereoRing.set(false)
            atomics.activeOutputChannelsWord.store(Int64(primaryRing.channels))
            return port
        }
        // APP-EDGE-10: surround AudioUnit refused -> fall back to pre-allocated stereo 2.0 ring + BS.775 fold-down!
        guard let stereoRing = fallbackStereoRing else { return nil }
        stereoRing.setLocalMuted(atomics.localMutedFlag.get())
        guard let fallback = ScreenAudioOutputUnit(ring: stereoRing), fallback.start() else { return nil }
        usingFallbackStereoRing.set(true)
        atomics.activeOutputChannelsWord.store(Int64(ScreenMediaConstants.audioChannels))
        return fallback
    }

    private func makeOutputPort(for targetRing: ScreenAudioRing) -> (any ScreenAudioOutputPort)? {
        let channelCount = targetRing.channels
        if let outputFactory {
            return outputFactory { buffer, frames in
                targetRing.read(into: buffer, count: frames * channelCount)
            }
        }
        return ScreenAudioOutputUnit(ring: targetRing)
    }

    private func stopOnLifecycleQueue() {
        routeMonitor.stop()
        outputPort?.stop()
        outputPort = nil
        primaryRing.resetWhileStopped()
        fallbackStereoRing?.resetWhileStopped()
        decodeQueue.async { [weak self] in
            self?.resetDecoderStateOnDecodeQueue()
        }
    }

    private func resetDecoderStateOnDecodeQueue() {
        packetRing.drainOnConsumer()
        lastSeq = nil
        seenResetGen = resetGen.get()
    }
}

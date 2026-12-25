// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 5 ms PC sound player: lock-free enqueue from `mediaReceive` onto
// `ThreadRole.screenAudio`, REDUNDANT single-packet recovery, bounded silence
// concealment, `kAudioUnitSubType_DefaultOutput` playout, and headphone-unplug
// route monitoring.

import DishCore
import Foundation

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
    private let ring = ScreenAudioRing()
    private let outputFactory: ScreenAudioOutputFactory
    private let routeMonitor: any ScreenOutputRouteMonitoring

    private let active = AtomicBool(false)
    private let pendingPackets = AtomicInt(0)
    private let decodedCount = AtomicInt(0)
    private let redundantCount = AtomicInt(0)
    private let concealedCount = AtomicInt(0)

    /// Owned by lifecycle callers (`start`/`stop` serialized on main or session owner).
    private var outputPort: (any ScreenAudioOutputPort)?
    // Owned exclusively by `decodeQueue`.
    private var decoder: ScreenOpusDecoder?
    private var lastSeq: UInt32?

    init(
        outputFactory: @escaping ScreenAudioOutputFactory = { ScreenAudioOutputUnit(render: $0) },
        routeMonitor: any ScreenOutputRouteMonitoring = ScreenOutputRouteMonitor()
    ) {
        self.outputFactory = outputFactory
        self.routeMonitor = routeMonitor
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
    }

    deinit {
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

    /// Start the DefaultOutput AudioUnit and CoreAudio output-route monitor.
    /// Returns false if the output unit could not be created or started.
    @discardableResult
    func start(onOutputLost: @escaping @Sendable () -> Void) -> Bool {
        guard !active.get() else { return true }
        let ring = ring
        let port = outputFactory { buffer, frames in
            ring.read(into: buffer, count: frames * ScreenMediaConstants.audioChannels)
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

    /// Stop playback, detach route listeners, and reset decode state cleanly.
    func stop() {
        active.set(false)
        routeMonitor.stop()
        outputPort?.stop()
        outputPort = nil
        ring.clear()
        let resetDecoder = {
            self.decoder = nil
            self.lastSeq = nil
            self.ring.resetWhileStopped()
        }
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            resetDecoder()
        } else {
            decodeQueue.sync(execute: resetDecoder)
        }
    }

    /// Lock-free producer entry point called from `ThreadRole.mediaReceive`.
    func enqueue(_ packet: ScreenAudioPacket) {
        guard active.get() else { return }
        let depth = pendingPackets.incrementAndGet()
        guard depth <= Self.maxQueuedPackets else {
            _ = pendingPackets.decrementAndGet()
            return
        }
        decodeQueue.async { [weak self] in
            guard let self else { return }
            _ = pendingPackets.decrementAndGet()
            guard active.get() else { return }
            decodeOnQueue(packet)
        }
    }

    /// Flush buffered audio on stream restart while keeping the output unit alive.
    func resetStreamState() {
        ring.clear()
        decodeQueue.async { [weak self] in
            guard let self else { return }
            decoder = nil
            lastSeq = nil
        }
    }

    // MARK: - Decode queue (`ThreadRole.screenAudio`)

    private func decodeOnQueue(_ packet: ScreenAudioPacket) {
        let codec = decoder ?? ScreenOpusDecoder()
        decoder = codec
        guard let codec else { return }

        if let prev = lastSeq {
            let delta = Int32(bitPattern: packet.seq &- prev)
            if delta <= 0 {
                return
            }
            if delta == 2, packet.flags.contains(.redundant), let prevPayload = packet.previous, !prevPayload.isEmpty {
                codec.decode(prevPayload) { ring.write($0) }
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
        codec.decode(packet.primary) { ring.write($0) }
        _ = decodedCount.incrementAndGet()
    }
}

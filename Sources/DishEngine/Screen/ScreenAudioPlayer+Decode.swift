// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// `ThreadRole.screenAudio` packet drain, 3-bank Opus/PCM16 decode,
// `ERR-WIRE-20` cross-channel REDUNDANT guard, and zero-alloc BS.775 fold-down.

import DishCore
import Foundation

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

extension ScreenAudioPlayer {

    func drainOnDecodeQueue() {
        let currentGen = resetGen.get()
        if currentGen != seenResetGen {
            seenResetGen = currentGen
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
        let flags = ScreenAudioFlags(rawValue: slot.flagsRaw)
        let isPcm16 = flags.contains(.pcm16)
        activePcm16Flag.set(isPcm16)

        // ERR-WIRE-20: reset lastSeq whenever in-band or negotiated channel layout changes
        // so cross-channel REDUNDANT is NEVER fed to the new decoder bank.
        let desiredChannels = flags.declaredChannels ?? Int(desiredInputChannelsWord.loadRelaxed())
        if desiredChannels != activeDecodeChannels {
            activeDecodeChannels = desiredChannels
            activeInputChannelsWord.store(Int64(desiredChannels))
            lastSeq = nil
        }
        guard let codec = decoderBank.decoder(for: activeDecodeChannels) else { return }
        let decodedChannels = codec.channelCount

        if let prev = lastSeq {
            let delta = Int32(bitPattern: slot.seq &- prev)
            if delta <= 0 {
                return
            }
            if delta == 2, flags.contains(.redundant), slot.previousCount > 0 {
                codec.decodeRaw(bytes: previousPtr, count: slot.previousCount, isPcm16: isPcm16) { pcm in
                    writeDecodedPcm(pcm, inputChannels: decodedChannels)
                }
                _ = redundantCount.incrementAndGet()
            } else if delta > 1 {
                let missing = min(Int(delta - 1), Self.maxConcealedGapPackets)
                for _ in 0 ..< missing {
                    codec.emitSilence { writeDecodedPcm($0, inputChannels: decodedChannels) }
                    _ = concealedCount.incrementAndGet()
                }
            }
        }
        lastSeq = slot.seq
        codec.decodeRaw(bytes: primaryPtr, count: slot.primaryCount, isPcm16: isPcm16) { pcm in
            writeDecodedPcm(pcm, inputChannels: decodedChannels)
        }
        _ = decodedCount.incrementAndGet()
    }

    /// Writes decoded `MPEG_5_1_A` / `MPEG_7_1_C` / stereo Float32 frames into `ring`,
    /// performing zero-alloc BS.775 fold-down (`ERR-WIRE-03`) or silent channel placement
    /// whenever `inputChannels != ring.channels`.
    private func writeDecodedPcm(_ pcm: UnsafeBufferPointer<Float>, inputChannels: Int) {
        let targetRing = ring
        let outCh = targetRing.channels
        if inputChannels == outCh {
            targetRing.write(pcm)
            return
        }
        guard let srcBase = pcm.baseAddress, inputChannels > 0 else { return }
        let frames = min(pcm.count / inputChannels, ScreenMediaConstants.audioFrameSamples)
        guard frames > 0 else { return }
        let outSamples = frames * outCh
        downmixScratch.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            if inputChannels > outCh {
                guard AudioChannelLayoutMath.foldDownBS775(
                    src: srcBase,
                    dst: dstBase,
                    frameCount: frames,
                    inputChannels: inputChannels,
                    outputChannels: outCh
                ) else { return }
            } else {
                Self.upPlaceChannels(src: srcBase, dst: dstBase, frames: frames, inCh: inputChannels, outCh: outCh)
            }
            targetRing.write(UnsafeBufferPointer(start: dstBase, count: outSamples))
        }
    }

    private static func upPlaceChannels(
        src: UnsafePointer<Float>,
        dst: UnsafeMutablePointer<Float>,
        frames: Int,
        inCh: Int,
        outCh: Int
    ) {
        dst.update(repeating: 0, count: frames * outCh)
        for frame in 0 ..< frames {
            let sBase = frame * inCh
            let dBase = frame * outCh
            if inCh == 2 {
                dst[dBase] = src[sBase]
                dst[dBase + 1] = src[sBase + 1]
            } else if inCh == 6, outCh == 8 {
                // MPEG_5_1_A [FL, FR, FC, LFE, RL, RR] -> MPEG_7_1_C [FL, FR, FC, LFE, 0, 0, RL, RR]
                dst[dBase] = src[sBase]
                dst[dBase + 1] = src[sBase + 1]
                dst[dBase + 2] = src[sBase + 2]
                dst[dBase + 3] = src[sBase + 3]
                dst[dBase + 6] = src[sBase + 4]
                dst[dBase + 7] = src[sBase + 5]
            }
        }
    }
}

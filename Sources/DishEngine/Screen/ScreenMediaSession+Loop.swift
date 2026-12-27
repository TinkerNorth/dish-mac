// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - MediaUdpSocketDelegate (runs exclusively on `ThreadRole.mediaReceive`)

extension ScreenMediaSession {

    func mediaSocketPollTimeoutMs() -> Int32 {
        (hasVideoOnLoop && frameStore.hasUnreportedOverdueFrame) ? 1 : MediaUdpSocket.defaultPollIntervalMs
    }

    func mediaSocketDidReceive(_ datagram: UnsafeRawBufferPointer, nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        guard let header = MediaCrypto.parseHeader(datagram), header.streamId == streamId,
              replay.shouldAccept(header.packetNumber),
              let (_, inner) = try? MediaCrypto.openDatagram(
                  datagram, aead: aead, key: hostToClientKey, expectedStreamId: streamId
              ) else { return }
        let streamNowUs = nowUs &- createdAtUs
        replay.commit(header.packetNumber, nowUs: streamNowUs)
        acceptedAnyDatagram = true
        lastAcceptedDatagramUs = nowUs
        stalledFlag.set(false)
        acceptedDatagramsWord.fetchAddRelaxed(1)
        recordReceivedBitrate(bytes: datagram.count, nowUs: nowUs)
        recordRateAndLoss(datagramBytes: datagram.count, nowUs: nowUs)
        handlePlaintext(inner, datagramBytes: datagram.count, nowUs: nowUs, streamNowUs: streamNowUs)
    }

    func mediaSocketDidTick(nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        let streamNowUs = nowUs &- createdAtUs
        drainDecodeCompletions(nowUs: nowUs, streamNowUs: streamNowUs)
        checkDecoderStall(streamNowUs: streamNowUs)
        checkPingCadence(nowUs: nowUs, streamNowUs: streamNowUs)
        checkPeriodicReport(nowUs: nowUs, streamNowUs: streamNowUs)
        checkLinkStall(nowUs: nowUs)
    }
}

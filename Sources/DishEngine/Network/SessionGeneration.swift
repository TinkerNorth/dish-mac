// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishAtomics
import DishCore
import Foundation

/// The key and token one session PUT installed, as one object, so a re-key
/// swaps both at once.
final class SessionGeneration: Sendable {
    /// Before any PUT, while the socket is closed: nothing is sent under it.
    static let unkeyed = SessionGeneration(key: SymmetricKey(data: Data(count: ProtocolConstants.cryptoKeySize)), token: 0)

    let key: SymmetricKey
    let token: UInt32

    init(key: SymmetricKey, token: UInt32) {
        self.key = key
        self.token = token
    }
}

/// `sendto`'s shape, so a test can stand in for the socket.
typealias SocketSend = (
    _ fd: Int32,
    _ bytes: UnsafeRawPointer?,
    _ count: Int,
    _ flags: Int32,
    _ address: UnsafePointer<sockaddr>?,
    _ addressLength: socklen_t
) -> Int

/// Inline value container for `SatelliteClient`'s atomic state words and counters.
struct SatelliteClientAtomics: Sendable {
    let fdWord = AtomicWord.allocate(-1)
    let sendCounterWord = AtomicWord.allocate()
    let protocolVersionWord = AtomicWord.allocate(Int64(ProtocolConstants.protocolVersionWhenAbsent))
    let screenGrantActive = AtomicBool(false)
    let lastReadScreenEpochWord = AtomicWord.allocate(0)
    let lastRecvCounter = AtomicCounter()
    let heartbeatRunning = AtomicBool(false)
    let ackRunning = AtomicBool(false)
    let missedAcks = AtomicInt(0)
    let connectionAlive = AtomicBool(true)
    let heartbeatAckWord = AtomicWord.allocate()
    let sessionCloseReason = AtomicInt(-1)
    let pendingAckMs = AtomicWord.allocate()

    func deallocate() {
        fdWord.deallocate()
        sendCounterWord.deallocate()
        protocolVersionWord.deallocate()
        lastReadScreenEpochWord.deallocate()
        heartbeatAckWord.deallocate()
        pendingAckMs.deallocate()
    }
}

/// Inline value container for `SatelliteClient`'s queues, keys, and wake-pipe FDs.
struct SatelliteClientQueues: Sendable {
    let lifecycleQueue = DispatchQueue(
        label: "dish.satellite.lifecycle",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    let lifecycleQueueKey = DispatchSpecificKey<UInt8>()
    let heartbeatQueue = ThreadRole.heartbeat.queue(label: "dish.satellite.heartbeat", qos: .userInteractive)
    let ackQueue = ThreadRole.receive.queue(label: "dish.satellite.ack", qos: .userInteractive)
    let ackQueueKey = DispatchSpecificKey<UInt8>()
    let receiveDrained = DispatchGroup()
    let wakeReadFd: Int32
    let wakeWriteFd: Int32

    init() {
        var fds: (Int32, Int32) = (-1, -1)
        let opened = withUnsafeMutablePointer(to: &fds) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
        }
        if opened == 0 {
            Self.configureWakeFd(fds.0)
            Self.configureWakeFd(fds.1)
            wakeReadFd = fds.0
            wakeWriteFd = fds.1
        } else {
            wakeReadFd = -1
            wakeWriteFd = -1
        }
        ackQueue.setSpecific(key: ackQueueKey, value: 1)
        lifecycleQueue.setSpecific(key: lifecycleQueueKey, value: 1)
    }

    func closeWakePipe() {
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
    }

    private static func configureWakeFd(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
}

/// Opens a DSCP EF + WMM AC_VO non-SIGPIPE UDP socket with 500 ms recv timeout.
func openSatelliteUdpSocket() -> Int32 {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { return -1 }
    var tos: Int32 = 0xB8
    _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
    _ = dish_socket_set_service_type(fd, DISH_NET_SERVICE_VO)
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var rtv = timeval(tv_sec: 0, tv_usec: 500_000)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

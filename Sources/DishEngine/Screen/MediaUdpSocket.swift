// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Raw POSIX IPv4 UDP media-lane socket for protocol 6 screen & sound streaming:
// ephemeral port, DSCP AF41 (IP_TOS = 0x88), 4 MiB SO_RCVBUF (2 MiB fallback),
// SO_NOSIGPIPE, best-effort IP_DONTFRAG, and a zero-lock self-pipe poll loop
// on `ThreadRole.mediaReceive`.

import Darwin
import DishAtomics
import DishCore
import Foundation

/// Event handler invoked exclusively on the socket's `ThreadRole.mediaReceive` thread.
protocol MediaSocketDelegate: AnyObject, Sendable {
    func mediaSocketDidReceive(_ datagram: UnsafeRawBufferPointer, nowUs: UInt64)
    func mediaSocketDidTick(nowUs: UInt64)
    func mediaSocketPollTimeoutMs() -> Int32
}

extension MediaSocketDelegate {
    func mediaSocketPollTimeoutMs() -> Int32 {
        MediaUdpSocket.defaultPollIntervalMs
    }
}

/// Raw POSIX IPv4 UDP socket with lock-free send and a single-thread `poll()`
/// receive + periodic tick loop on `ThreadRole.mediaReceive`.
final class MediaUdpSocket: @unchecked Sendable {

    static let defaultPollIntervalMs: Int32 = 25
    private static let preferredReceiveBufferBytes: Int32 = 4 * 1024 * 1024
    private static let fallbackReceiveBufferBytes: Int32 = 2 * 1024 * 1024
    private static let receiveCapacity = 2048
    private static let receiveBatchSize = 32

    let localPort: UInt16
    let receiveBufferBytes: Int

    private let fdWord: AtomicWord
    private let wakeReadFd: Int32
    private let wakeWriteFd: Int32
    private let running = AtomicBool(false)
    private let stopped = DispatchGroup()
    private let receiveBatchBuffer: UnsafeMutablePointer<UInt8>
    private let receiveBatchLengths: UnsafeMutablePointer<Int>
    private let queue = ThreadRole.mediaReceive.queue(label: "dish.screen.mediaReceive", qos: .userInteractive)
    private let queueKey = DispatchSpecificKey<UInt8>()

    init?() {
        guard let (fd, port) = Self.openBoundSocket() else { return nil }
        localPort = port
        receiveBufferBytes = Self.readReceiveBufferBytes(fd)
        fdWord = AtomicWord.allocatePadded(Int64(fd))
        let pipes = Self.openWakePipe()
        wakeReadFd = pipes.read
        wakeWriteFd = pipes.write
        receiveBatchBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.receiveBatchSize * Self.receiveCapacity)
        receiveBatchLengths = UnsafeMutablePointer<Int>.allocate(capacity: Self.receiveBatchSize)
        receiveBatchLengths.initialize(repeating: 0, count: Self.receiveBatchSize)
        queue.setSpecific(key: queueKey, value: 1)
    }

    private static func openBoundSocket() -> (fd: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        configureSocketOptions(fd)
        var bindAddr = sockaddr_in()
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_addr.s_addr = in_addr_t(INADDR_ANY).bigEndian
        bindAddr.sin_port = 0
        let bound = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return nil
        }
        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &actualLen)
            }
        }
        guard gotName == 0 else {
            Darwin.close(fd)
            return nil
        }
        return (fd, UInt16(bigEndian: actual.sin_port))
    }

    private static func openWakePipe() -> (read: Int32, write: Int32) {
        var pipes: (Int32, Int32) = (-1, -1)
        let opened = withUnsafeMutablePointer(to: &pipes) { ptr in
            ptr.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
        }
        guard opened == 0 else { return (-1, -1) }
        configureNonBlocking(pipes.0)
        configureNonBlocking(pipes.1)
        return (pipes.0, pipes.1)
    }

    deinit {
        close()
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        fdWord.deallocatePadded()
        receiveBatchBuffer.deallocate()
        receiveBatchLengths.deallocate()
    }

    /// Start the `poll()` loop on `ThreadRole.mediaReceive`.
    /// Captures `delegate` strongly on the receive loop thread for its lifetime
    /// (zero cross-thread weak-ref race and zero per-packet `swift_weakLoadStrong`).
    func start(delegate: any MediaSocketDelegate) {
        guard !running.getAndSet(true) else { return }
        drainWakePipe()
        let group = stopped
        group.enter()
        queue.async { [weak self, delegate] in
            defer { group.leave() }
            self?.runLoop(delegate: delegate)
        }
    }

    /// Wake the `poll()` loop immediately (e.g. when a decoded frame completes).
    func wake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }

    /// Stop the receive loop, wait for it to drain, and close the UDP socket.
    func close() {
        stopLoop()
        let retired = Int32(truncatingIfNeeded: fdWord.exchange(-1))
        if retired >= 0 {
            Darwin.close(retired)
        }
    }

    /// Non-blocking stop request: clears the run flag and wakes `poll()` immediately
    /// without waiting for the loop thread to exit.
    func requestStop() {
        if running.getAndSet(false) {
            wake()
        }
    }

    /// Stop only the receive loop while keeping the bound port open for reuse.
    func stopLoop() {
        requestStop()
        if DispatchQueue.getSpecific(key: queueKey) == nil {
            _ = stopped.wait(timeout: .now() + 1.0)
            drainWakePipe()
        }
    }

    /// Non-blocking lock-free datagram send.
    @discardableResult
    func send(_ bytes: UnsafeRawBufferPointer, to destination: sockaddr_in) -> Bool {
        let fd = Int32(truncatingIfNeeded: fdWord.load())
        guard fd >= 0, let base = bytes.baseAddress, !bytes.isEmpty else { return false }
        var addr = destination
        let sent = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.sendto(fd, base, bytes.count, MSG_DONTWAIT, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return sent == bytes.count
    }

    /// Resolve an IPv4 dotted-quad host + port into a `sockaddr_in`.
    static func resolveIPv4(host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
        return addr
    }

    /// Monotonic microsecond clock (`CLOCK_UPTIME_RAW`).
    static func monotonicNowUs() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
    }

    // MARK: - Loop

    private func runLoop(delegate: any MediaSocketDelegate) {
        while running.get() {
            let keepGoing = autoreleasepool { () -> Bool in
                let fd = Int32(truncatingIfNeeded: fdWord.load())
                guard fd >= 0 else { return false }
                let timeoutMs = delegate.mediaSocketPollTimeoutMs()
                let ready = pollOnce(socketFd: fd, timeoutMs: timeoutMs)
                if ready < 0 {
                    return errno == EINTR
                }
                if ready > 0 {
                    drainSocket(fd, delegate: delegate)
                }
                guard running.get() else { return false }
                delegate.mediaSocketDidTick(nowUs: Self.monotonicNowUs())
                return true
            }
            if !keepGoing {
                break
            }
        }
    }

    private func pollOnce(socketFd: Int32, timeoutMs: Int32) -> Int32 {
        var pfds = (
            pollfd(fd: socketFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        )
        let nfds: nfds_t = wakeReadFd >= 0 ? 2 : 1
        let ready = withUnsafeMutablePointer(to: &pfds) { ptr in
            ptr.withMemoryRebound(to: pollfd.self, capacity: 2) {
                Darwin.poll($0, nfds, timeoutMs)
            }
        }
        if ready > 0, wakeReadFd >= 0, (pfds.1.revents & Int16(POLLIN)) != 0 {
            drainWakePipe()
        }
        return ready
    }

    private func drainSocket(_ fd: Int32, delegate: any MediaSocketDelegate) {
        while running.get() {
            let received = Int(dish_udp_recv_batch(
                fd,
                receiveBatchBuffer,
                Self.receiveCapacity,
                UInt32(Self.receiveBatchSize),
                receiveBatchLengths
            ))
            guard received > 0 else { break }
            let nowUs = Self.monotonicNowUs()
            for idx in 0 ..< received {
                guard running.get() else { return }
                let length = receiveBatchLengths[idx]
                guard length > 0 else { continue }
                let ptr = UnsafeRawPointer(receiveBatchBuffer.advanced(by: idx * Self.receiveCapacity))
                delegate.mediaSocketDidReceive(UnsafeRawBufferPointer(start: ptr, count: length), nowUs: nowUs)
            }
            if received < Self.receiveBatchSize {
                break
            }
        }
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var byte: UInt8 = 0
        while Darwin.read(wakeReadFd, &byte, 1) > 0 {}
    }

    private static func configureSocketOptions(_ fd: Int32) {
        configureNonBlocking(fd)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // DSCP AF41 (TOS 0x88) + Wi-Fi WMM AC_VI (`SO_NET_SERVICE_TYPE`), best-effort.
        var tos = ScreenMediaConstants.dscpAf41Tos
        _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
        _ = dish_socket_set_service_type(fd, DISH_NET_SERVICE_VI)
        // Don't-fragment for path MTU probing, best-effort.
        _ = setsockopt(fd, IPPROTO_IP, IP_DONTFRAG, &one, socklen_t(MemoryLayout<Int32>.size))
        // 4 MiB receive buffer with 2 MiB fallback for bursty 4K/120 keyframe flights.
        var rcvBuf = preferredReceiveBufferBytes
        if setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            rcvBuf = fallbackReceiveBufferBytes
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))
        }
    }

    private static func configureNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    private static func readReceiveBufferBytes(_ fd: Int32) -> Int {
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &value, &length) == 0 else { return 0 }
        return Int(value)
    }
}

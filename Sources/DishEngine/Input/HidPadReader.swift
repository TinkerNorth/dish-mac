// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Direct reader: one IOHIDManager on a thread of its own, whose run loop
// carries every Direct pad's report callback, so input never waits behind
// the main thread. Each device is opened with kIOHIDOptionsTypeNone: Dish
// reads the reports alongside macOS and never seizes the device (seizing a
// game controller is not possible through public API, and would blind
// GameController). Enumerating and reading gamepad usages needs no Input
// Monitoring permission and no entitlement, so no access is asked for them.
// Dish sends a Switch pad whose full reports have not arrived the start
// sequence (the USB handshake at 3 Mbit, the timeout disable, full report
// mode and the IMU enable): macOS's driver leaves the Pro and the N64 silent. A Steam
// Controller is opened only once the user picks Direct, since reading it
// turns its keyboard and mouse off, and the 2026 pad's one interface, like
// either pad's one device over Bluetooth, carries its keyboard and mouse, so
// macOS asks for Input Monitoring before it opens: the standing is read
// first, and the user asked off this thread, since asking blocks until they
// answer. A Steam Controller's writes run on its own output's queue, never
// here.

import DishCore
import Foundation
import IOKit.hid
import IOKit.hidsystem
import os

final class IOKitHidPadReader: HidPadReading, @unchecked Sendable {
    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "Direct")
    static let threadName = "com.tinkernorth.dish.hid"
    /// How often the lanes are checked against the devices macOS lists.
    static let reconcileSeconds: CFTimeInterval = 1
    /// How often a Switch pad's stream is checked; the start sequence goes
    /// out one packet per tick, so starting one pad never stalls another's
    /// reports behind a sleep.
    static let streamWatchSeconds: CFTimeInterval = 0.25
    private static let nsPerMs: UInt64 = 1_000_000

    private struct Entry {
        let device: IOHIDDevice
        let lane: HidPadLane
        let registryId: UInt64
        let hasRegistryEntryId: Bool
    }

    /// The reader thread's run loop, once it runs.
    private let runLoopBox = TrackedLock<UncheckedControllerTransfer<CFRunLoop?>>(
        UncheckedControllerTransfer(value: nil),
        "direct.runLoop"
    )
    private let started = AtomicBool(false)

    // Touched only on the reader's thread.
    private var manager: IOHIDManager?
    private var entries = HidEntryRegistry<Entry>()
    /// The start sequence's watch per Switch lane, by slot id.
    private var watches: [String: SwitchStreamWatch] = [:]
    /// On-demand timers: nil whenever 0 Direct / Switch pads exist so the HID
    /// thread burns zero idle wakeups. Presence reconciliation runs off the
    /// `.userInteractive` HID report thread on `reconcileQueue`.
    private var reconcileTimer: DispatchSourceTimer?
    private var streamWatchTimer: CFRunLoopTimer?
    /// Snapshot of active IORegistry entry IDs polled by `reconcileQueue` at 1 Hz
    /// without invoking `IOHIDManagerCopyDevices` on the HID report thread.
    private let watchedRegistryIds = TrackedLock<Set<UInt64>>([], "direct.reconcileIds")
    private let reconcileQueue = DispatchQueue(
        label: "com.tinkernorth.dish.hid.reconcile",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )
    /// The opt-in lanes a claim opened, by slot id; every other lane opens
    /// as it arrives.
    private var opened: Set<String> = []
    /// Asking for Input Monitoring blocks until the user answers
    /// (`IOHIDRequestAccess` waits on TCC with no timeout), so it runs here,
    /// never on the reader's thread.
    private let accessQueue = DispatchQueue(label: "com.tinkernorth.dish.hid.access", qos: .userInitiated)
    /// Switch start-sequence `IOHIDDeviceSetReport` writes can block in IOKit,
    /// so run them off the shared `hidReader` report thread.
    private let writeQueue = DispatchQueue(label: "com.tinkernorth.dish.hid.writes", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var wiring: HidPadWiring?
    private var events: HidPadEvents?
    /// What the data adds to the table, read as each device arrives.
    private var served = ServedDirectModels.none

    init() {}

    func start(wiring: HidPadWiring, events: HidPadEvents) {
        guard !started.getAndSet(true) else { return }
        let thread = Thread { [self] in run(wiring: wiring, events: events) }
        thread.name = Self.threadName
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func release(slotId: String) {
        perform { [self] in releaseOnThread(slotId) }
    }

    func claim(slotId: String) {
        perform { [self] in claimOnThread(slotId, asked: false) }
    }

    func unclaim(slotId: String) {
        perform { [self] in unclaimOnThread(slotId) }
    }

    func useServedModels(_ served: ServedDirectModels) {
        perform { [self] in self.served = served }
    }

    func checkInputMonitoringAccess(_ completion: @escaping @Sendable (InputMonitoringAccess?) -> Void) {
        accessQueue.async {
            completion(Self.inputMonitoringAccess())
        }
    }

    /// The thread's whole life: the manager scheduled on its run loop, then
    /// the run loop until the process ends.
    private func run(wiring: HidPadWiring, events: HidPadEvents) {
        ThreadRole.hidReader.enterThread()
        self.wiring = wiring
        self.events = events
        served = wiring.served
        guard let runLoop = CFRunLoopGetCurrent() else { return }
        runLoopBox.withLock { $0 = UncheckedControllerTransfer(value: runLoop) }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerSetDeviceMatchingMultiple(manager, hidPadMatching(served: wiring.served) as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, hidPadMatched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, hidPadRemoved, context)
        IOHIDManagerScheduleWithRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
        self.manager = manager
        CFRunLoopRun()
    }

    /// Arms or disarms the off-thread 1 Hz reconcile and 4 Hz Switch stream-watch
    /// timers so 0 Direct/Switch pads produce 0 idle wakeups and device presence
    /// polling never blocks the `.userInteractive` HID report thread.
    private func syncTimers() {
        guard let runLoop = CFRunLoopGetCurrent() else { return }
        let trackedIds = Set(entries.reading.compactMap { $0.hasRegistryEntryId ? $0.registryId : nil })
        watchedRegistryIds.withLock { $0 = trackedIds }
        syncReconcileTimer(needed: !trackedIds.isEmpty)
        syncStreamWatchTimer(on: runLoop, needed: !watches.isEmpty)
    }

    private func syncStreamWatchTimer(on runLoop: CFRunLoop, needed: Bool) {
        if needed {
            guard streamWatchTimer == nil else { return }
            let firstFire = CFAbsoluteTimeGetCurrent() + Self.streamWatchSeconds
            let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, firstFire, Self.streamWatchSeconds, 0, 0) { [weak self] _ in
                autoreleasepool {
                    self?.tickStreams()
                }
            }
            if let timer {
                CFRunLoopTimerSetTolerance(timer, 0.05)
                CFRunLoopAddTimer(runLoop, timer, .defaultMode)
                streamWatchTimer = timer
            }
        } else if let timer = streamWatchTimer {
            CFRunLoopTimerInvalidate(timer)
            streamWatchTimer = nil
        }
    }

    private func syncReconcileTimer(needed: Bool) {
        if needed {
            guard reconcileTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: reconcileQueue)
            timer.schedule(
                deadline: .now() + Self.reconcileSeconds,
                repeating: Self.reconcileSeconds,
                leeway: .milliseconds(250)
            )
            timer.setEventHandler { [weak self] in
                self?.reconcileOffThread()
            }
            timer.resume()
            reconcileTimer = timer
        } else if let timer = reconcileTimer {
            timer.cancel()
            reconcileTimer = nil
        }
    }

    private func perform(_ work: @escaping () -> Void) {
        guard let runLoop = runLoopBox.withLock({ $0.value }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - On the reader's thread

    /// A device that matches several rules arrives once per rule; only its
    /// first reference opens a lane.
    fileprivate func matched(_ device: IOHIDDevice) {
        let (registryId, hasRegistryEntryId) = Self.registryIdentity(of: device)
        guard !entries.knows(registryId), let wiring, let events, let classified = hidPadCandidate(
            Self.properties(of: device),
            served: served
        ) else { return }
        let service = IOHIDDeviceGetService(device)
        let candidate = classified.with(usbDevice: usbDeviceListing(ofHidService: service, transport: classified.transport))
        let taken = Set(entries.reading.map(\.lane.slotId))
        let slotId = lowestFreeSlotId(base: directSlotBase(vendorId: candidate.vendorId, productId: candidate.productId), taken: taken)
        let writes = DirectWrites()
        let writer = IOKitReportWriter(device: device)
        let output = candidate.steamPlan.map { SteamOutput(slotId: slotId, plan: $0, writer: writer, writes: writes) }
        let openedNs = DispatchTime.now().uptimeNanoseconds
        let lane = HidPadLane(slotId: slotId, candidate: candidate, wiring: wiring, openedNs: openedNs, output: output, writes: writes)
        let waitsForAClaim = candidate.model?.rule == .optIn
        guard waitsForAClaim || open(device, lane: lane) else { return }
        entries.file(registryId, Entry(device: device, lane: lane, registryId: registryId, hasRegistryEntryId: hasRegistryEntryId))
        startWatching(lane)
        syncTimers()
        events.arrived(HidPadArrival(slotId: slotId, lane: lane, probe: .live(device)))
    }

    // MARK: - An opt-in pad

    /// The open is where macOS would ask for Input Monitoring, so the
    /// standing is read first, without a prompt: the device opens only when
    /// no prompt can come of it, the user is asked off this thread, and a
    /// refusal goes to the main actor.
    private func claimOnThread(_ slotId: String, asked: Bool) {
        guard let entry = entries.reading.first(where: { $0.lane.slotId == slotId }) else { return }
        if opened.contains(slotId) {
            entry.lane.output?.claimed()
            return
        }
        let needsInputMonitoring = entry.lane.candidate.needsInputMonitoring
        let access = needsInputMonitoring ? Self.inputMonitoringAccess() : .granted
        switch claimStep(needsInputMonitoring: needsInputMonitoring, access: access, asked: asked) {
        case .open: openClaimed(entry)
        case .ask: askForInputMonitoring(slotId)
        case .refuse: refuse(entry, .inputMonitoring)
        }
    }

    /// The answer is read back on the reader's thread, which decides again.
    private func askForInputMonitoring(_ slotId: String) {
        accessQueue.async { [self] in
            // The grant is read again through IOHIDCheckAccess once back on the reader's thread.
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            perform { [self] in claimOnThread(slotId, asked: true) }
        }
    }

    private func openClaimed(_ entry: Entry) {
        let status = openStatus(entry.device, lane: entry.lane)
        guard status == kIOReturnSuccess else { return refuse(entry, claimRefusal(status)) }
        opened.insert(entry.lane.slotId)
        entry.lane.output?.claimed()
    }

    private func refuse(_ entry: Entry, _ refusal: ClaimRefusal) {
        let word = String(describing: refusal)
        Self.log.error("DIRECT claim refused id=\(entry.lane.slotId, privacy: .public) refusal=\(word, privacy: .public)")
        events?.refused(entry.lane.slotId, refusal)
    }

    /// `IOHIDCheckAccess` reads the standing without prompting.
    private static func inputMonitoringAccess() -> InputMonitoringAccess {
        blockingRegion("direct.checkAccess")
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .undecided
        }
    }

    private func unclaimOnThread(_ slotId: String) {
        guard let entry = entries.reading.first(where: { $0.lane.slotId == slotId }) else { return }
        entry.lane.output?.release()
    }

    private func startWatching(_ lane: HidPadLane) {
        guard lane.startsWithSwitchSequence else { return }
        watches[lane.slotId] = SwitchStreamWatch(openedMs: Self.nowMs())
    }

    // MARK: - The Switch start sequence

    private func tickStreams() {
        let nowMs = Self.nowMs()
        for entry in entries.reading where entry.lane.startsWithSwitchSequence {
            watchStream(entry, nowMs: nowMs)
        }
    }

    private func watchStream(_ entry: Entry, nowMs: Int64) {
        let slotId = entry.lane.slotId
        guard var watch = watches[slotId] else { return }
        let lastFullReportMs = entry.lane.lastFullReportNs.map(Self.ms)
        switch watch.due(lastFullReportMs: lastFullReportMs, nowMs: nowMs) {
        case .streaming:
            watch.noteStreaming()
        case .wait:
            break
        case let .send(step):
            send(step, to: entry)
            watch.noteSent(step, nowMs: nowMs)
        }
        watches[slotId] = watch
    }

    /// One packet of the sequence as an output report dispatched off the
    /// shared `hidReader` thread so blocking IOKit writes and logging never
    /// stall other pads' input reports.
    private func send(_ step: SwitchStartStep, to entry: Entry) {
        let packet = switchStartPacket(step)
        let reportId = CFIndex(switchStartReportId(step))
        let device = UncheckedControllerTransfer(value: entry.device)
        let writes = entry.lane.writes
        let slotId = entry.lane.slotId
        let stepName = String(describing: step)
        writeQueue.async {
            var bytes = packet
            blockingRegion("direct.setReport")
            let status = IOHIDDeviceSetReport(device.value, kIOHIDReportTypeOutput, reportId, &bytes, bytes.count)
            writes.record(route: .setReport, reportId: UInt8(truncatingIfNeeded: reportId), status: status)
            Self.log.info("DIRECT start id=\(slotId, privacy: .public) step=\(stepName, privacy: .public) status=\(status)")
        }
    }

    private static func nowMs() -> Int64 {
        ms(DispatchTime.now().uptimeNanoseconds)
    }

    private static func ms(_ ns: UInt64) -> Int64 {
        Int64(ns / nsPerMs)
    }

    private func open(_ device: IOHIDDevice, lane: HidPadLane) -> Bool {
        let status = openStatus(device, lane: lane)
        guard status == kIOReturnSuccess else {
            Self.log.error("DIRECT open failed id=\(lane.slotId, privacy: .public) status=\(status)")
            return false
        }
        return true
    }

    /// The lane is retained for the callback until `close` unregisters it.
    private func openStatus(_ device: IOHIDDevice, lane: HidPadLane) -> IOReturn {
        let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard status == kIOReturnSuccess else { return status }
        let context = Unmanaged.passRetained(lane).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, lane.buffer, lane.capacity, hidPadReportCallback, context)
        return status
    }

    /// The device leaves once, whichever of its references reports it.
    fileprivate func removed(_ device: IOHIDDevice) {
        guard let entry = entries.remove(Self.registryId(of: device)) else { return }
        end(entry)
    }

    private func end(_ entry: Entry) {
        close(entry)
        syncTimers()
        events?.removed(entry.lane.slotId)
    }

    /// A lane that stops being read takes its start sequence's watch with it.
    private func forgetWatch(_ entry: Entry) {
        watches.removeValue(forKey: entry.lane.slotId)
    }

    /// The device stays known as released, so its other reference never
    /// opens a lane GameController already reads.
    private func releaseOnThread(_ slotId: String) {
        guard let entry = entries.release(where: { $0.lane.slotId == slotId }) else { return }
        close(entry)
        syncTimers()
    }

    /// An opt-in lane no claim opened has nothing to close.
    private func close(_ entry: Entry) {
        forgetWatch(entry)
        entry.lane.output?.deviceGone()
        let slotId = entry.lane.slotId
        let wasOpen = entry.lane.candidate.model?.rule != .optIn || opened.contains(slotId)
        opened.remove(slotId)
        guard wasOpen else { return }
        IOHIDDeviceRegisterInputReportCallback(entry.device, entry.lane.buffer, entry.lane.capacity, nil, nil)
        IOHIDDeviceClose(entry.device, IOOptionBits(kIOHIDOptionsTypeNone))
        Unmanaged.passUnretained(entry.lane).release()
    }
}

private extension IOKitHidPadReader {
    /// Polls IORegistry entry presence on `.utility` `reconcileQueue` and posts
    /// back to the HID run loop only when a tracked device actually vanished.
    func reconcileOffThread() {
        autoreleasepool {
            let tracked = watchedRegistryIds.withLock { $0 }
            guard !tracked.isEmpty else { return }
            let vanished = tracked.filter { !Self.isRegistryEntryPresent($0) }
            guard !vanished.isEmpty else { return }
            perform { [self] in
                autoreleasepool {
                    for registryId in vanished {
                        if let entry = entries.remove(registryId) {
                            end(entry)
                        }
                    }
                }
            }
        }
    }

    static func isRegistryEntryPresent(_ registryId: UInt64) -> Bool {
        guard let matching = IORegistryEntryIDMatching(registryId) else { return true }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return false }
        IOObjectRelease(service)
        return true
    }

    /// The IORegistry entry behind a reference: the identity every reference
    /// IOHIDManager hands back for one device shares.
    static func registryIdentity(of device: IOHIDDevice) -> (id: UInt64, fromRegistry: Bool) {
        var registryId: UInt64 = 0
        let status = IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &registryId)
        if status == KERN_SUCCESS {
            return (registryId, true)
        }
        return (UInt64(UInt(bitPattern: ObjectIdentifier(device).hashValue)), false)
    }

    static func registryId(of device: IOHIDDevice) -> UInt64 {
        registryIdentity(of: device).id
    }

    static func properties(of device: IOHIDDevice) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: hidPadPropertyKeys.compactMap { key in
            IOHIDDeviceGetProperty(device, key as CFString).map { (key, $0 as Any) }
        })
    }
}

/// The manager's match callback, on the reader's run loop.
private func hidPadMatched(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    autoreleasepool {
        Unmanaged<IOKitHidPadReader>.fromOpaque(context).takeUnretainedValue().matched(device)
    }
}

/// The manager's removal callback, on the reader's run loop.
private func hidPadRemoved(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    autoreleasepool {
        Unmanaged<IOKitHidPadReader>.fromOpaque(context).takeUnretainedValue().removed(device)
    }
}

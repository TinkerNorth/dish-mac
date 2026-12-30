// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The XUSB reader's bus in the app: IOKit's matching notifications on the
// reader's queue, and IOUSBHost to open what they find. A wired 360 pad's
// device is vendor-class, and no Apple driver configures one: the composite
// driver matches device classes 0 and 7 and the interface-association class
// only, and macOS's own XboxGamepad.dext gives each Microsoft pad a
// device-level personality of its own beside its interface one. So a
// vendor-class device's interfaces appear only once someone selects its
// configuration, and Dish selects the first one of a model it reads when
// none is selected. Every device is watched and the reader asks, as each
// arrives, whether it reads its model by the data in force then; every
// interface is watched too, since IOUSBHostInterface matching takes only the
// USB class specification's key combinations, and the reader decides which
// it reads.

import DishCore
import Foundation
import IOKit
import IOUSBHost
import os

/// A device with no configuration selected publishes no interfaces.
func usbDeviceNeedsConfiguration(currentConfiguration: Int?) -> Bool {
    (currentConfiguration ?? 0) == 0
}

/// The keys a device's identity is read under as it arrives.
private let usbDeviceIdentityKeys = [UsbInterfaceKey.vendorId, UsbInterfaceKey.productId]

/// The interface properties the reader decides on, and the release it
/// reports.
let xusbInterfaceKeys = [
    UsbInterfaceKey.vendorId, UsbInterfaceKey.productId, UsbInterfaceKey.interfaceClass,
    UsbInterfaceKey.interfaceSubclass, UsbInterfaceKey.interfaceProtocol, UsbInterfaceKey.deviceRelease
]

final class IOUSBHostXusbBus: XusbBus, @unchecked Sendable {
    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "Direct")

    // Touched only on the reader's queue.
    private var queue: DispatchQueue?
    private var events: XusbBusEvents?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    init() {}

    /// The notifications end with the bus; it goes on the reader's queue, so
    /// no callback runs as it does.
    deinit {
        for iterator in iterators {
            IOObjectRelease(iterator)
        }
        if let port {
            IONotificationPortDestroy(port)
        }
    }

    func start(queue: DispatchQueue, events: XusbBusEvents) {
        self.queue = queue
        self.events = events
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)
        self.port = port
        watch(matching(kIOUSBHostDeviceClassName, [:]), kIOFirstMatchNotification, xusbDevicesMatched)
        watch(matching(kIOUSBHostInterfaceClassName, [:]), kIOFirstMatchNotification, xusbInterfacesMatched)
        watch(matching(kIOUSBHostInterfaceClassName, [:]), kIOTerminatedNotification, xusbInterfacesTerminated)
    }

    /// Draining the iterator once arms the notification and hands over every
    /// service already there.
    private func watch(_ matching: CFDictionary, _ kind: String, _ callback: IOServiceMatchingCallback) {
        guard let port else { return }
        var iterator: io_iterator_t = 0
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = IOServiceAddMatchingNotification(port, kind, matching, callback, context, &iterator)
        guard status == KERN_SUCCESS else { return Self.log.error("XUSB watch failed kind=\(kind, privacy: .public) status=\(status)") }
        iterators.append(iterator)
        callback(context, iterator)
    }

    fileprivate func devicesMatched(_ iterator: io_iterator_t) {
        for service in drainIterator(iterator) {
            configureIfRead(service)
            IOObjectRelease(service)
        }
    }

    /// Only a device of a model the reader reads is configured.
    private func configureIfRead(_ service: io_service_t) {
        let identity = registryProperties(service, keys: usbDeviceIdentityKeys)
        let vendorId = UInt16(clamping: identity[UsbInterfaceKey.vendorId] as? Int ?? 0)
        let productId = UInt16(clamping: identity[UsbInterfaceKey.productId] as? Int ?? 0)
        guard events?.reads(vendorId, productId) == true else { return }
        configureIfNeeded(service)
    }

    /// Each interface arrives with its device's interfaces, read off the
    /// IORegistry for the diagnostics file.
    fileprivate func interfacesMatched(_ iterator: io_iterator_t) {
        for service in drainIterator(iterator) {
            let properties = registryProperties(service, keys: xusbInterfaceKeys)
            let port = IOUSBHostXusbPort(service)
            let arrival = XusbInterfaceArrival(
                registryId: registryId(of: service),
                properties: properties,
                port: port,
                usbDevice: usbDeviceListing(above: service)
            )
            events?.arrived(arrival)
            IOObjectRelease(service)
        }
    }

    fileprivate func interfacesTerminated(_ iterator: io_iterator_t) {
        for service in drainIterator(iterator) {
            events?.removed(registryId(of: service))
            IOObjectRelease(service)
        }
    }

    /// Opening the device holds it only while the configuration is selected;
    /// a device another client holds stays as it is.
    private func configureIfNeeded(_ service: io_service_t) {
        let current = registryValue(service, IOUSBHostDevicePropertyKey.currentConfiguration.rawValue) as? Int
        guard usbDeviceNeedsConfiguration(currentConfiguration: current), let queue else { return }
        blockingRegion("xusb.configure")
        do {
            let device = try IOUSBHostDevice(__ioService: service, options: [], queue: queue, interestHandler: nil)
            defer { device.destroy() }
            let configuration = try device.configurationDescriptor(with: 0).pointee.bConfigurationValue
            try device.__configure(withValue: Int(configuration), matchInterfaces: true)
            Self.log.info("XUSB configured device=\(registryId(of: service)) configuration=\(configuration)")
        } catch {
            Self.log.error("XUSB configure refused device=\(registryId(of: service)) status=\(ioReturn(of: error))")
        }
    }
}

private func matching(_ className: String, _ keys: [String: Int]) -> CFDictionary {
    let dictionary = IOServiceMatching(className) as NSMutableDictionary
    dictionary.addEntries(from: keys)
    return dictionary
}

/// The identity every notification about one service shares.
private func registryId(of service: io_service_t) -> UInt64 {
    var registryId: UInt64 = 0
    let status = IORegistryEntryGetRegistryEntryID(service, &registryId)
    return status == KERN_SUCCESS ? registryId : UInt64(service)
}

private func xusbDevicesMatched(context: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    guard let context else { return }
    Unmanaged<IOUSBHostXusbBus>.fromOpaque(context).takeUnretainedValue().devicesMatched(iterator)
}

private func xusbInterfacesMatched(context: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    guard let context else { return }
    Unmanaged<IOUSBHostXusbBus>.fromOpaque(context).takeUnretainedValue().interfacesMatched(iterator)
}

private func xusbInterfacesTerminated(context: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    guard let context else { return }
    Unmanaged<IOUSBHostXusbBus>.fromOpaque(context).takeUnretainedValue().interfacesTerminated(iterator)
}

// MARK: - One interface

final class IOUSBHostXusbPort: XusbPort {
    private let service: io_service_t

    init(_ service: io_service_t) {
        IOObjectRetain(service)
        self.service = service
    }

    deinit {
        IOObjectRelease(service)
    }

    /// IOUSBHost opens an interface for one client: another app's or a
    /// driver's hold refuses it.
    func open(queue: DispatchQueue) throws -> XusbOpenInterface {
        let interface = try IOUSBHostInterface(__ioService: service, options: [], queue: queue, interestHandler: nil)
        do {
            return try IOUSBHostXusbInterface(interface)
        } catch {
            interface.destroy()
            throw error
        }
    }
}

final class IOUSBHostXusbInterface: XusbOpenInterface {
    let input: UsbInputPipe
    let output: UsbOutputPipe?
    let endpoints: BundleEndpoints
    private let interface: IOUSBHostInterface
    private let inputPipe: IOUSBHostInputPipe
    private let outputPipe: IOUSBHostOutputPipe?

    init(_ interface: IOUSBHostInterface) throws {
        guard let pair = xusbEndpoints(interfaceEndpoints(interface)) else {
            throw NSError(domain: IOUSBHostErrorDomain, code: Int(kIOReturnNotFound))
        }
        let inputPipe = try IOUSBHostInputPipe(interface, pair.input)
        let outputPipe = try pair.output.map { try IOUSBHostOutputPipe(interface, $0) }
        self.inputPipe = inputPipe
        self.outputPipe = outputPipe
        input = inputPipe
        output = outputPipe
        endpoints = BundleEndpoints(input: pair.input.address, output: pair.output?.address)
        self.interface = interface
    }

    func close() {
        inputPipe.abort()
        outputPipe?.close()
        interface.destroy()
    }
}

final class IOUSBHostInputPipe: UsbInputPipe {
    private let pipe: IOUSBHostPipe
    /// Memory the controller writes each report into, the pipe's for its life.
    private let data: NSMutableData
    private let bytes: UnsafeMutablePointer<UInt8>
    private let capacity: Int

    init(_ interface: IOUSBHostInterface, _ endpoint: UsbEndpoint) throws {
        pipe = try interface.copyPipe(withAddress: Int(endpoint.address))
        capacity = Int(endpoint.maxPacketSize)
        data = try interface.ioData(withCapacity: capacity)
        bytes = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
    }

    func received(_ length: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: bytes, count: min(length, capacity))
    }

    func read(_ completion: @escaping UsbReadCompletion) -> IOReturn {
        do {
            try pipe.enqueueIORequest(with: data, completionTimeout: 0, completionHandler: completion)
            return kIOReturnSuccess
        } catch {
            return ioReturn(of: error)
        }
    }

    /// The read in flight completes as aborted on the reader's queue, after
    /// this returns: a synchronous abort would wait on that queue.
    func abort() {
        abortAsynchronously(pipe)
    }
}

/// Written on the pad's output queue, which a write holds until the pad
/// takes the report. Reuses DMA-mapped `interface.ioData` buffers keyed by
/// exact report length (`ioData`'s length is immutable per `IOUSBHostObject.h`),
/// synchronized against `close()` before `interface.destroy()`.
final class IOUSBHostOutputPipe: UsbOutputPipe, @unchecked Sendable {
    private struct State {
        var closed = false
        var dmaBuffers: [Int: UncheckedTransfer<NSMutableData>] = [:]
    }

    private let interface: IOUSBHostInterface
    private let pipe: IOUSBHostPipe
    private let maxPacketSize: Int
    private let state = TrackedLock(State(), "xusb.outputPipe")

    init(_ interface: IOUSBHostInterface, _ endpoint: UsbEndpoint) throws {
        self.interface = interface
        pipe = try interface.copyPipe(withAddress: Int(endpoint.address))
        maxPacketSize = Int(endpoint.maxPacketSize)
        let rumbleSize = xusbRumbleStop.count
        if rumbleSize > 0, rumbleSize <= maxPacketSize,
           let preallocated = try? interface.ioData(withCapacity: rumbleSize)
        {
            state.withLock { $0.dmaBuffers[rumbleSize] = UncheckedTransfer(value: preallocated) }
        }
    }

    func write(_ bytes: [UInt8]) -> IOReturn {
        guard let data = outputBuffer(for: bytes) else {
            return kIOReturnNotOpen
        }
        blockingRegion("xusb.write")
        do {
            try pipe.__sendIORequest(with: data, bytesTransferred: nil, completionTimeout: 0)
            return kIOReturnSuccess
        } catch {
            return ioReturn(of: error)
        }
    }

    /// Marks the pipe closed, releases cached `interface.ioData` DMA buffers
    /// before `interface.destroy()`, and aborts any transfer in flight.
    func close() {
        let shouldAbort = state.withLock { current -> Bool in
            guard !current.closed else { return false }
            current.closed = true
            current.dmaBuffers.removeAll()
            return true
        }
        if shouldAbort {
            abortAsynchronously(pipe)
        }
    }

    private func outputBuffer(for bytes: [UInt8]) -> NSMutableData? {
        let count = bytes.count
        return state.withLock { current -> NSMutableData? in
            guard !current.closed else { return nil }
            guard count > 0, count <= maxPacketSize else {
                return NSMutableData(bytes: bytes, length: count)
            }
            let dma: NSMutableData
            if let cached = current.dmaBuffers[count] {
                dma = cached.value
            } else if let allocated = try? interface.ioData(withCapacity: count) {
                current.dmaBuffers[count] = UncheckedTransfer(value: allocated)
                dma = allocated
            } else {
                return NSMutableData(bytes: bytes, length: count)
            }
            bytes.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    dma.mutableBytes.copyMemory(from: base, byteCount: count)
                }
            }
            return dma
        }
    }

    /// The write in flight fails as aborted after this returns, so the
    /// caller never waits on the queue that write holds.
    func abort() {
        abortAsynchronously(pipe)
    }
}

private func abortAsynchronously(_ pipe: IOUSBHostPipe) {
    do {
        try pipe.__abort(with: .asynchronous)
    } catch {
        IOUSBHostXusbBus.log.error("XUSB abort failed status=\(ioReturn(of: error))")
    }
}

// MARK: - The interface's endpoints

/// The endpoint descriptors after one, within the interface's own.
private struct EndpointWalk {
    let configuration: UnsafePointer<IOUSBConfigurationDescriptor>
    let interface: UnsafePointer<IOUSBInterfaceDescriptor>

    func next(after current: UnsafeRawPointer) -> UnsafePointer<IOUSBEndpointDescriptor>? {
        IOUSBGetNextEndpointDescriptor(configuration, interface, current.assumingMemoryBound(to: IOUSBDescriptorHeader.self))
    }
}

/// The low 11 bits of `wMaxPacketSize` are the size; the rest count extra
/// transactions per microframe.
private let usbPacketSizeMask: UInt16 = 0x07FF

private func interfaceEndpoints(_ interface: IOUSBHostInterface) -> [UsbEndpoint] {
    let walk = EndpointWalk(configuration: interface.configurationDescriptor, interface: interface.interfaceDescriptor)
    guard let first = walk.next(after: UnsafeRawPointer(walk.interface)) else { return [] }
    return sequence(first: first) { walk.next(after: UnsafeRawPointer($0)) }.map(usbEndpoint)
}

private func usbEndpoint(_ descriptor: UnsafePointer<IOUSBEndpointDescriptor>) -> UsbEndpoint {
    let endpoint = descriptor.pointee
    let size = UInt16(littleEndian: endpoint.wMaxPacketSize) & usbPacketSizeMask
    return UsbEndpoint(address: endpoint.bEndpointAddress, attributes: endpoint.bmAttributes, maxPacketSize: size)
}

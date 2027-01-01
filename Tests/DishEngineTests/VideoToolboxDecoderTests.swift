// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// VideoToolbox H.264 & HEVC Annex B decode tests using real bitstreams
// produced by `VTCompressionSession` on this Mac.

import CoreMedia
import CoreVideo
import DishCore
import Foundation
import VideoToolbox
import XCTest
@testable import DishEngine

enum AnnexBTestEncoder {

    private final class Collector: @unchecked Sendable {
        var frames: [[UInt8]] = []
        let codec: ScreenVideoCodec
        init(codec: ScreenVideoCodec) {
            self.codec = codec
        }
    }

    static func encodeFrames(
        codec: ScreenVideoCodec,
        width: Int = 320,
        height: Int = 180,
        count: Int = 3,
        hdr10: Bool = false
    ) throws -> [[UInt8]] {
        let collector = Collector(codec: codec)
        let session = try makeCompressionSession(codec: codec, width: width, height: height, hdr10: hdr10, collector: collector)
        defer { VTCompressionSessionInvalidate(session) }
        for idx in 0 ..< count {
            let pb = hdr10
                ? try makeSolidP010Buffer(width: width, height: height, luma10: UInt16(200 + idx * 120))
                : try makeSolidNV12Buffer(width: width, height: height, luma: UInt8(60 + idx * 40))
            let pts = CMTime(value: Int64(idx), timescale: 60)
            let props: CFDictionary? = idx == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pb,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: props,
                sourceFrameRefcon: nil,
                infoFlagsOut: nil
            )
            XCTAssertEqual(status, noErr)
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        return collector.frames
    }

    private static func makeCompressionSession(
        codec: ScreenVideoCodec,
        width: Int,
        height: Int,
        hdr10: Bool,
        collector: Collector
    ) throws -> VTCompressionSession {
        let codecType: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let callback: VTCompressionOutputCallback = { refCon, _, status, _, sampleBuffer in
            guard status == noErr, let refCon, let sampleBuffer else { return }
            let box = Unmanaged<Collector>.fromOpaque(refCon).takeUnretainedValue()
            if let annexB = AnnexBTestEncoder.sampleBufferToAnnexB(sampleBuffer, codec: box.codec) {
                box.frames.append(annexB)
            }
        }
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: Unmanaged.passUnretained(collector).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw XCTSkip("VTCompressionSession unavailable for \(codec.rawValue) (status=\(status))")
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        if hdr10, codec == .hevc {
            try configureHdr10Session(session)
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private static func configureHdr10Session(_ session: VTCompressionSession) throws {
        let profileStatus = VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: kVTProfileLevel_HEVC_Main10_AutoLevel
        )
        guard profileStatus == noErr else {
            VTCompressionSessionInvalidate(session)
            throw XCTSkip("HEVC Main10 encoder unavailable on this host (status=\(profileStatus))")
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_2020)
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_TransferFunction,
            value: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        )
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_2020)
    }

    private static func makeSolidP010Buffer(width: Int, height: Int, luma10: UInt16) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pb = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let yVal = luma10 << 6
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt16.self) {
            let count = (CVPixelBufferGetBytesPerRowOfPlane(pb, 0) / 2) * CVPixelBufferGetHeightOfPlane(pb, 0)
            for idx in 0 ..< count {
                yBase[idx] = yVal
            }
        }
        let neutralChroma: UInt16 = 512 << 6
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)?.assumingMemoryBound(to: UInt16.self) {
            let count = (CVPixelBufferGetBytesPerRowOfPlane(pb, 1) / 2) * CVPixelBufferGetHeightOfPlane(pb, 1)
            for idx in 0 ..< count {
                uvBase[idx] = neutralChroma
            }
        }
        return pb
    }

    private static func makeSolidNV12Buffer(width: Int, height: Int, luma: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pb = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            memset(yBase, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * CVPixelBufferGetHeightOfPlane(pb, 0))
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            memset(uvBase, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * CVPixelBufferGetHeightOfPlane(pb, 1))
        }
        return pb
    }

    private static func sampleBufferToAnnexB(_ sampleBuffer: CMSampleBuffer, codec: ScreenVideoCodec) -> [UInt8]? {
        var out: [UInt8] = []
        let startCode: [UInt8] = [0, 0, 0, 1]
        if let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if codec == .h264 {
                appendH264Sets(format: format, startCode: startCode, into: &out)
            } else {
                appendHevcSets(format: format, startCode: startCode, into: &out)
            }
        }
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var totalLen = 0
        var rawPtr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
                  dataBuffer,
                  atOffset: 0,
                  lengthAtOffsetOut: nil,
                  totalLengthOut: &totalLen,
                  dataPointerOut: &rawPtr
              ) == kCMBlockBufferNoErr,
              let rawPtr else { return nil }

        let bytes = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: UInt8.self)
        var offset = 0
        while offset + 4 <= totalLen {
            let nalLen = (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
            offset += 4
            guard nalLen > 0, offset + nalLen <= totalLen else { break }
            out.append(contentsOf: startCode)
            out.append(contentsOf: UnsafeBufferPointer(start: bytes.advanced(by: offset), count: nalLen))
            offset += nalLen
        }
        return out.isEmpty ? nil : out
    }

    private static func appendH264Sets(format: CMVideoFormatDescription, startCode: [UInt8], into out: inout [UInt8]) {
        var count = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        )
        for idx in 0 ..< count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr {
                out.append(contentsOf: startCode)
                out.append(contentsOf: UnsafeBufferPointer(start: ptr, count: size))
            }
        }
    }

    private static func appendHevcSets(format: CMVideoFormatDescription, startCode: [UInt8], into out: inout [UInt8]) {
        var count = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        )
        for idx in 0 ..< count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr {
                out.append(contentsOf: startCode)
                out.append(contentsOf: UnsafeBufferPointer(start: ptr, count: size))
            }
        }
    }
}

final class VideoToolboxDecoderTests: XCTestCase {

    func testDecodesAnnexBH264ToIOSurfaceNV12AndResetsCleanly() throws {
        try verifyCodec(.h264)
    }

    func testDecodesAnnexBHevcToIOSurfaceNV12() throws {
        try verifyCodec(.hevc)
    }

    func testOutputPixelFormatSelectsP010ForHevcHdr10AndNv12Otherwise() {
        XCTAssertEqual(
            VideoToolboxDecoder.outputPixelFormat(codec: .hevc, isHdr10: true),
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        )
        XCTAssertEqual(
            VideoToolboxDecoder.outputPixelFormat(codec: .hevc, isHdr10: false),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
        XCTAssertEqual(
            VideoToolboxDecoder.outputPixelFormat(codec: .h264, isHdr10: false),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
        XCTAssertEqual(
            VideoToolboxDecoder.outputPixelFormat(codec: .h264, isHdr10: true),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
    }

    func testDecodesAnnexBHevcMain10ToIOSurfaceP010() throws {
        let frames = try AnnexBTestEncoder.encodeFrames(codec: .hevc, width: 320, height: 180, count: 2, hdr10: true)
        XCTAssertEqual(frames.count, 2)

        let mailbox = ScreenFrameMailbox()
        let completions = DecodeCompletionRing()
        let decoder = VideoToolboxDecoder(
            codec: .hevc,
            initialHdr10: true,
            frameMailbox: mailbox,
            completions: completions,
            onEventReady: {}
        )
        defer { decoder.invalidate() }

        for (idx, frameBytes) in frames.enumerated() {
            decoder.submit(
                frameNumber: UInt32(idx + 1),
                bytes: frameBytes,
                completeAtUs: UInt64(idx * 16666),
                isHdr10: true
            )
        }
        XCTAssertEqual(collectDecodedFrames(completions, count: 2), [1, 2])
        let latest = try XCTUnwrap(mailbox.takeLatest())
        XCTAssertTrue(latest.isHdr10)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(latest.pixelBuffer), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(latest.pixelBuffer), "zero-copy HDR10 Metal requires IOSurface backing")
    }

    func testDecodeCompletionRingHandlesConcurrentMultiProducerStress() {
        let ring = DecodeCompletionRing()
        let producerCount = 4
        let itemsPerProducer = 500
        let pushedCount = AtomicCounter()
        let poppedCount = AtomicCounter()
        let producersDone = AtomicBool(false)

        let consumerDone = expectation(description: "consumer drained all events")
        DispatchQueue.global(qos: .userInteractive).async {
            while !producersDone.get() || poppedCount.current() < pushedCount.current() {
                if ring.pop() != nil {
                    poppedCount.increment()
                } else {
                    Thread.sleep(forTimeInterval: 0.0002)
                }
            }
            consumerDone.fulfill()
        }

        let group = DispatchGroup()
        for producer in 0 ..< producerCount {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                defer { group.leave() }
                Self.pushStressBatch(ring: ring, producer: producer, count: itemsPerProducer, pushedCount: pushedCount)
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        producersDone.set(true)
        wait(for: [consumerDone], timeout: 5.0)
        XCTAssertEqual(pushedCount.current(), UInt64(producerCount * itemsPerProducer))
        XCTAssertEqual(poppedCount.current(), UInt64(producerCount * itemsPerProducer))
    }

    private static func pushStressBatch(ring: DecodeCompletionRing, producer: Int, count: Int, pushedCount: AtomicCounter) {
        for idx in 0 ..< count {
            let event: DecodeCompletionEvent = (idx % 3 == 0)
                ? .failed(generation: Int64(producer))
                : .decoded(
                    generation: Int64(producer),
                    frame: UInt32(idx + 1),
                    completeAtUs: UInt64(idx),
                    outputAtUs: UInt64(idx + 10),
                    decodeUs: 10,
                    sendTimeUs: UInt32(idx),
                    captureAgeUs: 100,
                    width: 320,
                    height: 180
                )
            var taken = ring.push(event)
            while !taken {
                Thread.sleep(forTimeInterval: 0.0001)
                taken = ring.push(event)
            }
            pushedCount.increment()
        }
    }

    func testScreenAudioOutputUnitClampsFrameCountToBufferSize() {
        XCTAssertEqual(ScreenAudioOutputUnit.clampedFrameCount(requested: 240, dataByteSize: 240 * 8, channels: 2), 240)
        XCTAssertEqual(ScreenAudioOutputUnit.clampedFrameCount(requested: 240, dataByteSize: 100 * 8, channels: 2), 100)
        XCTAssertEqual(ScreenAudioOutputUnit.clampedFrameCount(requested: 240, dataByteSize: 4, channels: 2), 0)
        XCTAssertEqual(ScreenAudioOutputUnit.clampedFrameCount(requested: 240, dataByteSize: 0, channels: 2), 0)
    }

    private func verifyCodec(_ codec: ScreenVideoCodec) throws {
        let frames = try AnnexBTestEncoder.encodeFrames(codec: codec, width: 320, height: 180, count: 3)
        XCTAssertEqual(frames.count, 3)

        let mailbox = ScreenFrameMailbox()
        let completions = DecodeCompletionRing()
        let decoder = VideoToolboxDecoder(
            codec: codec,
            frameMailbox: mailbox,
            completions: completions,
            onEventReady: {}
        )
        defer { decoder.invalidate() }

        for (idx, frameBytes) in frames.enumerated() {
            decoder.submit(frameNumber: UInt32(idx + 1), bytes: frameBytes, completeAtUs: UInt64(idx * 16666))
        }
        XCTAssertEqual(collectDecodedFrames(completions, count: 3), [1, 2, 3])
        let latest = try XCTUnwrap(mailbox.takeLatest())
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(latest.pixelBuffer), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(latest.pixelBuffer), "zero-copy Metal requires IOSurface backing")

        decoder.reset()
        decoder.submit(frameNumber: 10, bytes: frames[0], completeAtUs: 500_000)
        XCTAssertEqual(collectDecodedFrames(completions, count: 1), [10])
    }

    private func collectDecodedFrames(_ completions: DecodeCompletionRing, count: Int) -> [UInt32] {
        let deadline = Date().addingTimeInterval(5.0)
        var decoded: [UInt32] = []
        while decoded.count < count, Date() < deadline {
            while let event = completions.pop() {
                if case let .decoded(_, frame, _, _, _, _, _, width, height) = event {
                    XCTAssertEqual(width, 320)
                    XCTAssertEqual(height, 180)
                    decoded.append(frame)
                }
            }
            if decoded.count < count {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
        }
        return decoded
    }
}

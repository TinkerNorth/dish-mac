// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Stateful hardware cursor reassembler owned exclusively by `mediaReceive`:
// supports both the 13-byte `CURSOR_FLAG_STANDARD_SHAPE = 0x04` fast path
// and multi-chunk RGBA32 custom cursor bitmaps (`0x07 CURSOR`).

import DishCore
import Foundation

struct ScreenCursorAssembler {
    private var shapeGen: UInt16 = 0
    private var shapeWidth = 0
    private var shapeHeight = 0
    private var shapeHotspotX = 0
    private var shapeHotspotY = 0
    private var expectedChunks = 0
    private var chunks: [Int: Data] = [:]

    private var readyRgba: Data?
    private var readyWidth = 0
    private var readyHeight = 0
    private var readyHotspotX = 0
    private var readyHotspotY = 0
    private var readyGen: UInt16 = 0
    private var standardShape: ScreenStandardCursorShape?

    mutating func reset() {
        shapeGen = 0
        expectedChunks = 0
        chunks.removeAll(keepingCapacity: true)
        readyRgba = nil
        readyWidth = 0
        readyHeight = 0
        readyHotspotX = 0
        readyHotspotY = 0
        readyGen = 0
        standardShape = nil
    }

    mutating func ingest(_ packet: ScreenCursorPacket) -> ScreenCursorState {
        let visible = packet.flags.contains(.visible)
        if let standardId = packet.standardShapeId,
           let standard = ScreenStandardCursorShape(rawValue: standardId)
        {
            standardShape = standard
            readyRgba = nil
            readyWidth = 0
            readyHeight = 0
            readyGen = packet.shapeGen
            return ScreenCursorState(
                visible: visible,
                x: Int(packet.x),
                y: Int(packet.y),
                shapeGen: packet.shapeGen,
                standardShape: standard
            )
        }
        if packet.flags.contains(.hasShape) {
            ingestShapeChunk(packet)
        }
        return ScreenCursorState(
            visible: visible,
            x: Int(packet.x),
            y: Int(packet.y),
            hotspotX: readyHotspotX,
            hotspotY: readyHotspotY,
            shapeGen: readyGen,
            standardShape: readyRgba == nil ? standardShape : nil,
            rgbaWidth: readyWidth,
            rgbaHeight: readyHeight,
            rgbaBytes: readyRgba
        )
    }

    private mutating func ingestShapeChunk(_ packet: ScreenCursorPacket) {
        guard let chunk = packet.shape else { return }
        if packet.shapeGen != shapeGen {
            shapeGen = packet.shapeGen
            shapeWidth = Int(chunk.width)
            shapeHeight = Int(chunk.height)
            shapeHotspotX = Int(packet.hotspotX)
            shapeHotspotY = Int(packet.hotspotY)
            expectedChunks = Int(chunk.chunkTotal)
            chunks.removeAll(keepingCapacity: true)
        }
        guard expectedChunks > 0, Int(chunk.chunkIndex) < expectedChunks else { return }
        chunks[Int(chunk.chunkIndex)] = chunk.bytes
        guard chunks.count == expectedChunks else { return }
        var combined = Data()
        combined.reserveCapacity(shapeWidth * shapeHeight * 4)
        for idx in 0 ..< expectedChunks {
            if let piece = chunks[idx] {
                combined.append(piece)
            }
        }
        guard combined.count == shapeWidth * shapeHeight * 4 else { return }
        readyRgba = combined
        readyWidth = shapeWidth
        readyHeight = shapeHeight
        readyHotspotX = shapeHotspotX
        readyHotspotY = shapeHotspotY
        readyGen = shapeGen
        standardShape = nil
    }
}

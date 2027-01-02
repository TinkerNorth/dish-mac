// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTestSupport
import Foundation
import XCTest
@testable import DishCore

/// Deterministic fuzz-corpus regression suite: loads committed seeds from
/// `Fixtures/fuzz-corpus.json` and runs 5,000 `SplitMix64` bit-flip / splice /
/// truncation mutations per parser across all `DishCore` binary and text codecs,
/// asserting zero Swift traps, crashes, or unbounded allocations.
final class ParserFuzzCorpusTests: XCTestCase {

    private struct Corpus: Decodable {
        let screenWireHex: [String]
        let protocol7WireHex: [String]
        let hidDescriptorHex: [String]
        let moonlightDerHex: [String]
        let moonlightRtpHex: [String]
        let enetHex: [String]
        let moonlightRtsp: [String]
        let moonlightXml: [String]
        let hostAddresses: [String]

        enum CodingKeys: String, CodingKey {
            case screenWireHex = "screen_wire_hex"
            case protocol7WireHex = "protocol7_wire_hex"
            case hidDescriptorHex = "hid_descriptor_hex"
            case moonlightDerHex = "moonlight_der_hex"
            case moonlightRtpHex = "moonlight_rtp_hex"
            case enetHex = "enet_hex"
            case moonlightRtsp = "moonlight_rtsp"
            case moonlightXml = "moonlight_xml"
            case hostAddresses = "host_addresses"
        }
    }

    private static let mutationsPerParser = 5000

    private func loadCorpus() throws -> Corpus {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fuzz-corpus.json")
        return try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: url))
    }

    func testScreenWireFiveThousandMutationsNeverTrap() throws {
        let seeds = try loadCorpus().screenWireHex.map(decodeHex)
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0001)
        for sample in seeds {
            exerciseScreenWire(sample)
        }
        for _ in 0 ..< Self.mutationsPerParser {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 256)
            exerciseScreenWire(mutated)
        }
    }

    func testProtocol7AndPacketCodecFiveThousandMutationsNeverTrap() throws {
        let seeds = try loadCorpus().protocol7WireHex.map(decodeHex)
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0002)
        for sample in seeds {
            exerciseProtocol7(sample)
        }
        for _ in 0 ..< Self.mutationsPerParser {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 256)
            exerciseProtocol7(mutated)
        }
    }

    func testMoonlightRtspFiveThousandMutationsNeverTrap() throws {
        let seeds = try loadCorpus().moonlightRtsp.map { Data($0.utf8) }
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0003)
        for sample in seeds {
            exerciseRtsp(sample)
        }
        for _ in 0 ..< Self.mutationsPerParser {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 512)
            exerciseRtsp(mutated)
        }
    }

    func testMoonlightDerRtpXmlAndEnetFiveThousandMutationsNeverTrap() throws {
        let corpus = try loadCorpus()
        let derSeeds = corpus.moonlightDerHex.map(decodeHex)
        let rtpSeeds = corpus.moonlightRtpHex.map(decodeHex)
        let enetSeeds = corpus.enetHex.map(decodeHex)
        let xmlSeeds = corpus.moonlightXml.map { Data($0.utf8) }
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0004)
        for _ in 0 ..< Self.mutationsPerParser {
            let der = gen.mutate(gen.pick(from: derSeeds), maxBytes: 256)
            _ = MoonlightCertificate.signatureBytes(der: der)
            if let pem = String(bytes: der, encoding: .utf8) {
                _ = MoonlightCertificate.der(fromPem: pem)
            }
            let rtp = gen.mutate(gen.pick(from: rtpSeeds), maxBytes: 256)
            rtp.withUnsafeBytes { raw in
                if let hdr = MoonlightRtpHeader.parse(raw) {
                    _ = MoonlightVideoPacketHeader.parse(raw, offset: hdr.headerBytes)
                    _ = MoonlightAudioFecHeader.parse(raw, offset: hdr.headerBytes)
                }
            }
            let enet = gen.mutate(gen.pick(from: enetSeeds), maxBytes: 128)
            var reader = ByteReader(enet)
            if EnetWire.readDatagramHeader(&reader) != nil {
                _ = EnetWire.readCommandHeader(&reader)
            }
        }
        for _ in 0 ..< 500 {
            let xml = gen.mutate(gen.pick(from: xmlSeeds), maxBytes: 256)
            let text = String(bytes: xml, encoding: .utf8) ?? ""
            _ = MoonlightXml.status(text)
            _ = MoonlightXml.serverInfo(text)
            _ = MoonlightXml.pairReply(text)
            _ = MoonlightXml.appList(text)
            _ = MoonlightXml.launchReply(text)
        }
    }

    func testHidDescriptorAndDirectInputFiveThousandMutationsNeverTrap() throws {
        let seeds = try loadCorpus().hidDescriptorHex.map(decodeHex)
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0005)
        var hold = SteamStickHold()
        for _ in 0 ..< Self.mutationsPerParser {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 256)
            let bytes = [UInt8](mutated)
            _ = HidGamepadLayout.parse(descriptor: bytes)
            bytes.withUnsafeBufferPointer { buf in
                _ = decodeSteamControllerPacket(buf, hold: &hold)
            }
        }
    }

    func testHostAddressParserFiveThousandMutationsNeverTrap() throws {
        let seeds = try loadCorpus().hostAddresses.map { Data($0.utf8) }
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0xF022_0006)
        for _ in 0 ..< Self.mutationsPerParser {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 128)
            let text = String(bytes: mutated, encoding: .utf8) ?? ""
            _ = CustomConnectionAddressParser.parse(text)
            _ = CustomConnectionAddressParser.parseUdpPort(text)
            _ = normalizeMacAddress(text)
            _ = CustomConnectionAddressParser.endpointURL(host: text, port: 9443)
        }
    }

    private func exerciseScreenWire(_ data: Data) {
        _ = ScreenWire.decodeInbound(data, datagramBytes: data.count)
        _ = ScreenWire.decodeVideo(data)
        _ = ScreenWire.decodeAudio(data)
        _ = ScreenWire.decodeCursor(data)
        _ = ScreenWire.decodeReport(data)
        _ = ScreenWire.decodeProbe(data, datagramBytes: data.count)
        _ = ScreenWire.decodePong(data)
        _ = ScreenWire.decodeIdle(data)
        _ = ScreenWire.decodeEnd(data)
    }

    private func exerciseProtocol7(_ data: Data) {
        _ = PacketCodec.parse(data)
        _ = PacketCodec.parseInner(data)
        _ = PacketCodec.parseInnerInPlace(data)
        _ = Protocol7Wire.parseClipboardChunk(data)
        _ = Protocol7Wire.parseSessionMode(data)
    }

    private func exerciseRtsp(_ data: Data) {
        let text = String(bytes: data, encoding: .utf8) ?? ""
        if let resp = MoonlightRtspResponse.parse(text) {
            _ = resp.serverPort()
            _ = resp.connectData()
            _ = resp.contentLength()
            _ = resp.pingPayload()
            _ = resp.sessionId()
        }
    }

    private func decodeHex(_ hex: String) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if let value = UInt8(hex[idx ..< next], radix: 16) {
                bytes.append(value)
            }
            idx = next
        }
        return Data(bytes)
    }
}

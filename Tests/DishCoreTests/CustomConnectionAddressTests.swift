// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

final class CustomConnectionAddressTests: XCTestCase {

    func testParsesIpv4WithAndWithoutPort() {
        XCTAssertEqual(
            CustomConnectionAddressParser.parse(" 192.168.1.20 \n"),
            .success(ParsedCustomAddress(host: "192.168.1.20", port: nil, isIpv6: false))
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("192.168.1.20:9443"),
            .success(ParsedCustomAddress(host: "192.168.1.20", port: 9443, isIpv6: false))
        )
    }

    func testParsesLocalHostnameWithAndWithoutPort() {
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("den-pc.local"),
            .success(ParsedCustomAddress(host: "den-pc.local", port: nil, isIpv6: false))
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("den-pc.local:47989"),
            .success(ParsedCustomAddress(host: "den-pc.local", port: 47989, isIpv6: false))
        )
    }

    func testParsesBareAndBracketedIpv6WithPortGuard() {
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("fd00::1"),
            .success(ParsedCustomAddress(host: "fd00::1", port: nil, isIpv6: true))
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("[fd00::1]"),
            .success(ParsedCustomAddress(host: "fd00::1", port: nil, isIpv6: true))
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("[fd00::1]:9443"),
            .success(ParsedCustomAddress(host: "fd00::1", port: 9443, isIpv6: true))
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("2001:db8:0:0:0:0:0:1:9443"),
            .failure(.unbracketedIpv6Port)
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.parse("fd00::1:99999"),
            .failure(.unbracketedIpv6Port)
        )
    }

    func testRejectsEmptyInvalidPortsAndMalformedHosts() {
        XCTAssertEqual(CustomConnectionAddressParser.parse("   "), .failure(.empty))
        XCTAssertEqual(CustomConnectionAddressParser.parse("192.168.1.20:0"), .failure(.invalidPort))
        XCTAssertEqual(CustomConnectionAddressParser.parse("192.168.1.20:65536"), .failure(.invalidPort))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[fd00::1]:0"), .failure(.invalidPort))
        XCTAssertEqual(CustomConnectionAddressParser.parse("https://192.168.1.20"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("den pc.local"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[fd00::1"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[1::2::3]"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[:]"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[123456789:1]"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[:::1]"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("[fe80::1%]"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("999.999.999.999"), .failure(.invalidHost))
        XCTAssertEqual(CustomConnectionAddressParser.parse("user@192.168.1.20"), .failure(.invalidHost))
    }

    func testEndpointUrlBracketsIpv6AndRejectsHostSmuggling() {
        XCTAssertEqual(
            CustomConnectionAddressParser.endpointURL(host: "fd00::1", port: 47990)?.absoluteString,
            "https://[fd00::1]:47990"
        )
        XCTAssertEqual(
            CustomConnectionAddressParser.endpointURL(host: "[fd00::1]", port: 9443, path: "/api/pair?a=1")?.absoluteString,
            "https://[fd00::1]:9443/api/pair?a=1"
        )
        XCTAssertNil(CustomConnectionAddressParser.endpointURL(host: "evil.com/pwn", port: 9443))
        XCTAssertNil(CustomConnectionAddressParser.endpointURL(host: "10.0.0.1", port: 9443, path: "https://other.invalid/x"))
    }

    func testNormalizeMacAddressStrictlyValidatesAndRejectsZeroAndBroadcast() {
        XCTAssertEqual(normalizeMacAddress("aa:bb:cc:dd:ee:ff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(normalizeMacAddress(" aa-bb-cc-dd-ee-ff "), "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(normalizeMacAddress("aabbccddeeff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertNil(normalizeMacAddress("hello:AA:BB:CC:DD:EE:FF!"))
        XCTAssertNil(normalizeMacAddress("AA:BB-CC:DD:EE:FF"))
        XCTAssertNil(normalizeMacAddress("00:00:00:00:00:00"))
        XCTAssertNil(normalizeMacAddress("FF:FF:FF:FF:FF:FF"))
    }

    func testParsesOptionalUdpPort() {
        XCTAssertEqual(CustomConnectionAddressParser.parseUdpPort(""), 9876)
        XCTAssertEqual(CustomConnectionAddressParser.parseUdpPort(" 9880 "), 9880)
        XCTAssertNil(CustomConnectionAddressParser.parseUdpPort("0"))
        XCTAssertNil(CustomConnectionAddressParser.parseUdpPort("abc"))
    }
}

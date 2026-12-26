// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// GF(2^8) arithmetic over primitive polynomial x^8 + x^4 + x^3 + x^2 + 1
// (0x11D) and Cauchy Reed-Solomon parity coefficients for protocol 6.

import Foundation

/// Finite-field tables and operations over GF(2^8) (polynomial `0x11D`).
public enum GF256 {
    private static let tables: (exp: [UInt8], log: [UInt8], mul: [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 510)
        var log = [UInt8](repeating: 0, count: 256)
        var value = 1
        for power in 0 ..< 255 {
            exp[power] = UInt8(value)
            log[value] = UInt8(power)
            value <<= 1
            if (value & 0x100) != 0 {
                value ^= 0x11D
            }
        }
        for power in 255 ..< 510 {
            exp[power] = exp[power - 255]
        }
        var mul = [UInt8](repeating: 0, count: 256 * 256)
        for lhs in 1 ..< 256 {
            let logLhs = Int(log[lhs])
            let rowBase = lhs << 8
            for rhs in 1 ..< 256 {
                mul[rowBase | rhs] = exp[logLhs + Int(log[rhs])]
            }
        }
        return (exp, log, mul)
    }()

    /// Field product `lhs * rhs` in GF(2^8).
    public static func mul(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        tables.mul[(Int(lhs) << 8) | Int(rhs)]
    }

    /// Multiplicative inverse in GF(2^8). Precondition: `value != 0`.
    public static func inv(_ value: UInt8) -> UInt8 {
        precondition(value != 0, "zero has no inverse in GF(2^8)")
        return tables.exp[255 - Int(tables.log[Int(value)])]
    }

    /// Cauchy parity coefficient `inverse((255 - row) XOR position)`.
    public static func parityCoefficient(row: Int, position: Int) -> UInt8 {
        let denom = UInt8(truncatingIfNeeded: (255 - row) ^ position)
        return inv(denom)
    }

    /// Accumulate `dst[idx] ^= mul(coefficient, src[idx])` for `idx in 0..<src.count`.
    public static func mulAdd(dst: inout [UInt8], src: [UInt8], coefficient: UInt8) {
        guard coefficient != 0 else { return }
        let count = min(dst.count, src.count)
        if coefficient == 1 {
            for idx in 0 ..< count {
                dst[idx] ^= src[idx]
            }
            return
        }
        let rowBase = Int(coefficient) << 8
        let mulTable = tables.mul
        dst.withUnsafeMutableBufferPointer { dstBuf in
            src.withUnsafeBufferPointer { srcBuf in
                mulTable.withUnsafeBufferPointer { tableBuf in
                    for idx in 0 ..< count {
                        dstBuf[idx] ^= tableBuf[rowBase | Int(srcBuf[idx])]
                    }
                }
            }
        }
    }

    /// Scale `dst[idx] = mul(coefficient, dst[idx])` in place.
    public static func scaleInPlace(_ dst: inout [UInt8], coefficient: UInt8) {
        guard coefficient != 1 else { return }
        if coefficient == 0 {
            for idx in dst.indices {
                dst[idx] = 0
            }
            return
        }
        let rowBase = Int(coefficient) << 8
        let mulTable = tables.mul
        dst.withUnsafeMutableBufferPointer { dstBuf in
            mulTable.withUnsafeBufferPointer { tableBuf in
                for idx in 0 ..< dstBuf.count {
                    dstBuf[idx] = tableBuf[rowBase | Int(dstBuf[idx])]
                }
            }
        }
    }
}

// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

/// Big-endian encoders — the on-wire protocol is network-byte-order throughout
/// (matches the putBE16 / putBE32 helpers in `satellite_jni.cpp`).
func putBE16(_ value: UInt16, into buf: inout [UInt8], at offset: Int) {
    buf[offset] = UInt8(truncatingIfNeeded: value >> 8)
    buf[offset + 1] = UInt8(truncatingIfNeeded: value)
}

func putBE32(_ value: UInt32, into buf: inout [UInt8], at offset: Int) {
    buf[offset] = UInt8(truncatingIfNeeded: value >> 24)
    buf[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
    buf[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
    buf[offset + 3] = UInt8(truncatingIfNeeded: value)
}

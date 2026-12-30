// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Which Mac an install belongs to, pure and IO-free: what it records of a Mac,
// and what it does with the identity it finds there. Reading the hardware and
// clearing the stores are the engine's, in `InstallIdentity`.

import Foundation

/// What an install does with the identity it finds.
public enum InstallVerdict: Equatable, Sendable {
    /// It is this Mac's, or macOS did not say which Mac this is.
    case keep
    /// No Mac is recorded: a first run, or the first run of a build that records one.
    case adopt
    /// It is another Mac's, copied here.
    case renew
}

/// Both are marks `installMacMark` made: `recorded` nil when none was, `here` nil when macOS did
/// not say which Mac this is.
public func installVerdict(recorded: String?, here: String?) -> InstallVerdict {
    guard let here else { return .keep }
    guard let recorded else { return .adopt }
    return recorded == here ? .keep : .renew
}

/// What an install records of a Mac: a SHA-256 behind a label of Dish's own, never the hardware
/// UUID itself, and the same however macOS spells the UUID.
public func installMacMark(hardwareUUID: String?) -> String? {
    guard let hardwareUUID, !hardwareUUID.isEmpty else { return nil }
    let spelled = UUID(uuidString: hardwareUUID)?.uuidString ?? hardwareUUID
    return sha256FingerprintHex(Data("com.tinkernorth.dish.install-mac:\(spelled)".utf8))
}

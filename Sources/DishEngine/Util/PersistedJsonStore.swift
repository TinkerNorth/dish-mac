// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import os

/// Outcome of loading persisted JSON from disk or `UserDefaults` (`X-15`).
/// Distinguishes genuine absence (safe to initialize empty and write later)
/// from permission/IO/corrupt-decode failures so a transient read error or
/// damaged file never silently resets and overwrites stored PCs or settings.
enum PersistedLoad<Value> {
    case absent
    case loaded(Value)
    case unreadable(Error)

    var isUnreadable: Bool {
        if case .unreadable = self {
            return true
        }
        return false
    }
}

enum PersistedJsonStore {
    private static let log = Logger(subsystem: "com.tinkernorth.dish", category: "storage")

    /// Loads and decodes a JSON file at `url`. Returns `.absent` ONLY when the
    /// file does not exist (`NSFileReadNoSuchFileError` / `ENOENT`); permission,
    /// I/O, and JSON decode failures return `.unreadable`.
    static func loadFile<Value: Decodable>(_ type: Value.Type, from url: URL) -> PersistedLoad<Value> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if isMissingFileError(error) {
                return .absent
            }
            log.error("failed to read \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .unreadable(error)
        }
        do {
            return try .loaded(JSONDecoder().decode(type, from: data))
        } catch {
            log.error("failed to decode \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .unreadable(error)
        }
    }

    /// Loads and decodes a JSON blob stored under `key` in `UserDefaults`.
    /// Returns `.absent` ONLY when `defaults.object(forKey: key) == nil`.
    static func loadDefaults<Value: Decodable>(
        _ type: Value.Type,
        from defaults: UserDefaults,
        key: String
    ) -> PersistedLoad<Value> {
        guard let raw = defaults.object(forKey: key) else {
            return .absent
        }
        guard let data = raw as? Data else {
            let error = CocoaError(.propertyListReadCorrupt)
            log.error("unexpected non-Data value for \(key, privacy: .public); preserving stored data")
            return .unreadable(error)
        }
        do {
            return try .loaded(JSONDecoder().decode(type, from: data))
        } catch {
            log.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public); preserving stored data")
            return .unreadable(error)
        }
    }

    /// Loads and decodes a UTF-8 JSON string stored under `key` in `UserDefaults`.
    /// Returns `.absent` ONLY when `defaults.object(forKey: key) == nil`.
    static func loadDefaultsString<Value: Decodable>(
        _ type: Value.Type,
        from defaults: UserDefaults,
        key: String
    ) -> PersistedLoad<Value> {
        guard let raw = defaults.object(forKey: key) else {
            return .absent
        }
        guard let string = raw as? String else {
            let error = CocoaError(.propertyListReadCorrupt)
            log.error("unexpected non-String value for \(key, privacy: .public); preserving stored data")
            return .unreadable(error)
        }
        do {
            return try .loaded(JSONDecoder().decode(type, from: Data(string.utf8)))
        } catch {
            log.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public); preserving stored data")
            return .unreadable(error)
        }
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isMissingFileError(underlying)
        }
        return false
    }
}

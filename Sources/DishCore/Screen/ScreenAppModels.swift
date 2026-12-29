// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

public enum ScreenAppArtVariant: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case cover
    case hero
    case logo
    case icon
}

public struct ScreenAppArtVariantInfo: Codable, Equatable, Hashable, Sendable {
    public var available: Bool
    public var etag: String?
    public var aspect: String?

    public init(available: Bool = false, etag: String? = nil, aspect: String? = nil) {
        self.available = available
        self.etag = etag
        self.aspect = aspect
    }

    private enum CodingKeys: String, CodingKey { case available, etag, aspect }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        aspect = try container.decodeIfPresent(String.self, forKey: .aspect)
    }
}

public struct ScreenAppArtCatalog: Codable, Equatable, Hashable, Sendable {
    public var cover: ScreenAppArtVariantInfo?
    public var hero: ScreenAppArtVariantInfo?
    public var logo: ScreenAppArtVariantInfo?
    public var icon: ScreenAppArtVariantInfo?

    public init(
        cover: ScreenAppArtVariantInfo? = nil,
        hero: ScreenAppArtVariantInfo? = nil,
        logo: ScreenAppArtVariantInfo? = nil,
        icon: ScreenAppArtVariantInfo? = nil
    ) {
        self.cover = cover
        self.hero = hero
        self.logo = logo
        self.icon = icon
    }

    public func info(for variant: ScreenAppArtVariant) -> ScreenAppArtVariantInfo? {
        switch variant {
        case .cover: cover
        case .hero: hero
        case .logo: logo
        case .icon: icon
        }
    }

    public var hasAnyAvailable: Bool {
        (cover?.available ?? false)
            || (hero?.available ?? false)
            || (logo?.available ?? false)
            || (icon?.available ?? false)
    }
}

public enum ScreenAppArtTarget: Sendable {
    case poster
    case landscape
}

public struct ScreenApp: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: ScreenAppKind
    public var name: String
    public var sortTitle: String?
    public var running: Bool
    public var closing: Bool
    public var closeState: ScreenCloseState
    public var installed: Bool
    public var source: String?
    public var category: String?
    public var steamAppId: Int?
    public var lastPlayed: Int64?
    public var playtimeMinutes: Int?
    public var sizeOnDiskBytes: Int64?
    public var releaseYear: Int?
    public var genres: [String]
    public var favorite: Bool
    public var hidden: Bool
    public var hasArt: Bool
    public var artEtag: String?
    public var art: ScreenAppArtCatalog?
    public var hdrSupported: Bool
    public var closable: Bool
    public var stillRunning: Bool
    public var sessionModeHint: ScreenSessionMode?

    public init(
        id: String,
        kind: ScreenAppKind,
        name: String,
        running: Bool = false,
        closing: Bool = false,
        closeState: ScreenCloseState? = nil,
        source: String? = nil,
        category: String? = nil,
        steamAppId: Int? = nil,
        hasArt: Bool = false,
        artEtag: String? = nil,
        closable: Bool? = nil,
        stillRunning: Bool = false,
        sessionModeHint: ScreenSessionMode? = nil,
        sortTitle: String? = nil,
        installed: Bool = true,
        lastPlayed: Int64? = nil,
        playtimeMinutes: Int? = nil,
        sizeOnDiskBytes: Int64? = nil,
        releaseYear: Int? = nil,
        genres: [String] = [],
        favorite: Bool = false,
        hidden: Bool = false,
        art: ScreenAppArtCatalog? = nil,
        hdrSupported: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.sortTitle = sortTitle
        self.running = running
        self.closing = closing
        self.closeState = closeState ?? (stillRunning ? .stillRunning : (closing ? .closing : .none))
        self.installed = installed
        self.source = source
        self.category = category
        self.steamAppId = steamAppId
        self.lastPlayed = lastPlayed
        self.playtimeMinutes = playtimeMinutes
        self.sizeOnDiskBytes = sizeOnDiskBytes
        self.releaseYear = releaseYear
        self.genres = genres
        self.favorite = favorite
        self.hidden = hidden
        self.hasArt = art.map(\.hasAnyAvailable) ?? hasArt
        self.artEtag = artEtag ?? art?.cover?.etag ?? art?.hero?.etag ?? art?.icon?.etag
        self.art = art
        self.hdrSupported = hdrSupported
        self.closable = closable ?? (kind != .desktop)
        self.stillRunning = stillRunning || self.closeState == .stillRunning
        self.sessionModeHint = sessionModeHint
    }

    public func hasArt(for variant: ScreenAppArtVariant) -> Bool {
        if let art {
            return art.info(for: variant)?.available ?? false
        }
        return variant == .cover ? hasArt : false
    }

    public func etag(for variant: ScreenAppArtVariant) -> String? {
        if let info = art?.info(for: variant), let etag = info.etag, !etag.isEmpty {
            return etag
        }
        return variant == .cover ? artEtag : nil
    }

    /// Selects the highest-priority available art variant matching Satellite's server-side
    /// fallback order (`cover -> hero -> icon` for posters; `hero -> cover -> icon` for landscape).
    public func preferredArtVariant(for target: ScreenAppArtTarget) -> (variant: ScreenAppArtVariant, etag: String?)? {
        let order: [ScreenAppArtVariant] = switch target {
        case .poster: [.cover, .hero, .icon]
        case .landscape: [.hero, .cover, .icon]
        }
        if let art {
            for variant in order {
                if let info = art.info(for: variant), info.available {
                    return (variant, info.etag)
                }
            }
            return nil
        }
        return hasArt ? (.cover, artEtag) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, sortTitle, running, closing, closeState, installed
        case source, category, steamAppId, lastPlayed, playtimeMinutes, sizeOnDiskBytes
        case releaseYear, genres, favorite, hidden, hasArt, artEtag, art, hdrSupported
        case closable, stillRunning, sessionModeHint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(ScreenAppKind.self, forKey: .kind) ?? .unknown("")
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        sortTitle = try container.decodeIfPresent(String.self, forKey: .sortTitle)
        running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
        closing = try container.decodeIfPresent(Bool.self, forKey: .closing) ?? false
        let rawStill = try container.decodeIfPresent(Bool.self, forKey: .stillRunning) ?? false
        if let rawCloseState = try container.decodeIfPresent(String.self, forKey: .closeState) {
            closeState = ScreenCloseState(wireName: rawCloseState)
        } else if rawStill {
            closeState = .stillRunning
        } else {
            closeState = closing ? .closing : .none
        }
        stillRunning = rawStill || closeState == .stillRunning
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? true
        source = try container.decodeIfPresent(String.self, forKey: .source)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        steamAppId = try container.decodeIfPresent(Int.self, forKey: .steamAppId)
        lastPlayed = Self.decodeTimestamp(from: container)
        playtimeMinutes = try container.decodeIfPresent(Int.self, forKey: .playtimeMinutes)
        sizeOnDiskBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeOnDiskBytes)
        releaseYear = try container.decodeIfPresent(Int.self, forKey: .releaseYear)
        genres = (try? container.decodeIfPresent([String].self, forKey: .genres)) ?? []
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        art = try? container.decodeIfPresent(ScreenAppArtCatalog.self, forKey: .art)
        let rawHasArt = try container.decodeIfPresent(Bool.self, forKey: .hasArt) ?? false
        hasArt = art.map(\.hasAnyAvailable) ?? rawHasArt
        artEtag = try container.decodeIfPresent(String.self, forKey: .artEtag) ?? art?.cover?.etag ?? art?.hero?.etag ?? art?.icon?.etag
        hdrSupported = try container.decodeIfPresent(Bool.self, forKey: .hdrSupported) ?? false
        closable = try container.decodeIfPresent(Bool.self, forKey: .closable) ?? (kind != .desktop)
        let rawHint = try container.decodeIfPresent(String.self, forKey: .sessionModeHint)
        sessionModeHint = rawHint.flatMap(ScreenSessionMode.init(rawValue:))
    }

    private static func decodeTimestamp(from container: KeyedDecodingContainer<CodingKeys>) -> Int64? {
        if let intVal = try? container.decodeIfPresent(Int64.self, forKey: .lastPlayed) {
            return intVal > 0 ? intVal : nil
        }
        if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: .lastPlayed), doubleVal > 0 {
            return Int64(doubleVal)
        }
        if let iso = try? container.decodeIfPresent(String.self, forKey: .lastPlayed),
           let date = try? Date.ISO8601FormatStyle().parse(iso)
        {
            return Int64(date.timeIntervalSince1970)
        }
        return nil
    }
}

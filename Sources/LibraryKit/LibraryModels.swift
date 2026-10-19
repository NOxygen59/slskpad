// The music library's data: tracks, what the listener did with them, playlists, artist groups.

import Foundation

public struct Track: Codable, Hashable, Identifiable, Sendable {
    /// The file's path relative to the library's root folder (stable across launches, unlike
    /// the app container's absolute path).
    public var id: String
    public var title: String
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genre: String?
    public var duration: Double
    public var fileSize: UInt64
    public var modified: Date
    public var addedAt: Date
    /// Key of the cached cover (shared by an album's tracks).
    public var artworkKey: String?
    public var sampleRate: Int?
    public var bitDepth: Int?

    public init(id: String, title: String, artist: String? = nil, albumArtist: String? = nil, album: String? = nil,
                trackNumber: Int? = nil, discNumber: Int? = nil, year: Int? = nil, genre: String? = nil,
                duration: Double = 0, fileSize: UInt64 = 0, modified: Date = Date(), addedAt: Date = Date(),
                artworkKey: String? = nil, sampleRate: Int? = nil, bitDepth: Int? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.genre = genre
        self.duration = duration
        self.fileSize = fileSize
        self.modified = modified
        self.addedAt = addedAt
        self.artworkKey = artworkKey
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
    }

    public static let unknownArtist = "Artiste inconnu"
    public static let unknownAlbum = "Album inconnu"

    /// The artist the track is filed under (the album's artist first, so compilations stay together).
    public var displayArtist: String { nonEmpty(albumArtist) ?? nonEmpty(artist) ?? Self.unknownArtist }
    public var trackArtist: String { nonEmpty(artist) ?? nonEmpty(albumArtist) ?? Self.unknownArtist }
    public var displayAlbum: String { nonEmpty(album) ?? Self.unknownAlbum }

    /// Identifies the album (artist + title), case-insensitively.
    public var albumKey: String { (displayArtist + "\u{1f}" + displayAlbum).lowercased() }

    public var fileExtension: String { (id as NSString).pathExtension.lowercased() }
    public var isLossless: Bool { ["flac", "wav", "aiff", "aif", "alac"].contains(fileExtension) || bitDepth != nil }

    /// Disc, then track number, then title: an album's order.
    public static func albumOrder(_ a: Track, _ b: Track) -> Bool {
        if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
        if let x = a.trackNumber, let y = b.trackNumber, x != y { return x < y }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

func nonEmpty(_ s: String?) -> String? {
    guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    return t
}

/// What the listener did with a track (kept apart from the scanned data, so a rescan keeps it).
public struct TrackStats: Codable, Hashable, Sendable {
    public var playCount = 0
    public var skipCount = 0
    public var lastPlayed: Date?
    public var favorite = false
    /// 0 (none) to 5 stars.
    public var rating = 0

    public init() {}
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var trackIDs: [String]
    public var created: Date
    public var updated: Date

    public init(name: String, trackIDs: [String] = []) {
        id = UUID()
        self.name = name
        self.trackIDs = trackIDs
        created = Date()
        updated = Date()
    }
}

/// A group of artists the listener puts together ("French touch": Daft Punk, Air, Justice…),
/// played and browsed as one.
public struct ArtistGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var artists: [String]
    /// An emoji or short symbol shown with the group.
    public var symbol: String
    public var created: Date

    public init(name: String, artists: [String] = [], symbol: String = "🎧") {
        id = UUID()
        self.name = name
        self.artists = artists
        self.symbol = symbol
        created = Date()
    }

    public func contains(_ track: Track) -> Bool {
        let names = Set(artists.map { $0.lowercased() })
        return names.contains(track.displayArtist.lowercased()) || names.contains(track.trackArtist.lowercased())
    }
}

/// Lists made from the library itself.
public enum SmartList: String, CaseIterable, Identifiable, Codable, Sendable {
    case favorites, recentlyAdded, mostPlayed, recentlyPlayed, neverPlayed, lossless

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .favorites: return "Favoris"
        case .recentlyAdded: return "Ajoutés récemment"
        case .mostPlayed: return "Les plus écoutés"
        case .recentlyPlayed: return "Écoutés récemment"
        case .neverPlayed: return "Jamais écoutés"
        case .lossless: return "Sans perte"
        }
    }

    public var symbol: String {
        switch self {
        case .favorites: return "heart.fill"
        case .recentlyAdded: return "clock.badge.plus"
        case .mostPlayed: return "chart.bar.fill"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .neverPlayed: return "sparkles"
        case .lossless: return "waveform"
        }
    }

    public func tracks(from all: [Track], stats: [String: TrackStats], now: Date = Date()) -> [Track] {
        switch self {
        case .favorites:
            return all.filter { stats[$0.id]?.favorite == true }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .recentlyAdded:
            let since = now.addingTimeInterval(-30 * 86_400)
            return all.filter { $0.addedAt >= since }.sorted { $0.addedAt > $1.addedAt }
        case .mostPlayed:
            return Array(all.filter { (stats[$0.id]?.playCount ?? 0) > 0 }
                .sorted { (stats[$0.id]?.playCount ?? 0) > (stats[$1.id]?.playCount ?? 0) }.prefix(100))
        case .recentlyPlayed:
            return Array(all.filter { stats[$0.id]?.lastPlayed != nil }
                .sorted { (stats[$0.id]?.lastPlayed ?? .distantPast) > (stats[$1.id]?.lastPlayed ?? .distantPast) }.prefix(100))
        case .neverPlayed:
            return all.filter { (stats[$0.id]?.playCount ?? 0) == 0 }.sorted { $0.addedAt > $1.addedAt }
        case .lossless:
            return all.filter(\.isLossless).sorted(by: Track.albumOrder)
        }
    }
}

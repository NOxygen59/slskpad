// Reading a track's tags: FLAC by our own parser (Vorbis comments, embedded picture, exact
// duration), other formats through AVFoundation, and the folder and file names for what's missing.

import AVFoundation
import Foundation

public struct TrackTags: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genre: String?
    public var duration: Double?
    public var sampleRate: Int?
    public var bitDepth: Int?
    public var picture: Data?

    public init() {}

    /// Fills what this one lacks from `other`.
    mutating func merge(_ other: TrackTags) {
        title = nonEmpty(title) ?? other.title
        artist = nonEmpty(artist) ?? other.artist
        albumArtist = nonEmpty(albumArtist) ?? other.albumArtist
        album = nonEmpty(album) ?? other.album
        trackNumber = trackNumber ?? other.trackNumber
        discNumber = discNumber ?? other.discNumber
        year = year ?? other.year
        genre = nonEmpty(genre) ?? other.genre
        duration = (duration ?? 0) > 0 ? duration : other.duration
        sampleRate = sampleRate ?? other.sampleRate
        bitDepth = bitDepth ?? other.bitDepth
        picture = picture ?? other.picture
    }
}

public enum Metadata {
    /// Formats iPadOS plays (Core Audio): no Ogg Vorbis or Opus there.
    public static let playableExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "aifc", "caf", "alac", "m4b"]

    /// Everything we can learn about the file at `url`, whose path in the library is `relativePath`.
    public static func read(_ url: URL, relativePath: String) async -> TrackTags {
        var tags = TrackTags()
        if url.pathExtension.lowercased() == "flac" {
            tags = (try? FLAC.read(url)) ?? TrackTags()
        }
        if url.pathExtension.lowercased() != "flac" || tags.duration == nil || tags.title == nil {
            tags.merge(await avFoundationTags(url))
        }
        // Names only fill gaps: a file tagged with its artist isn't filed under a folder's name.
        var guessed = fromPath(relativePath)
        if nonEmpty(tags.artist) != nil || nonEmpty(tags.albumArtist) != nil {
            guessed.artist = nil
            guessed.albumArtist = nil
        }
        tags.merge(guessed)
        return tags
    }

    // MARK: Names

    /// What the folder and file names say: "Artist/Album (2001)/01 - Title.flac",
    /// "Artist - Album [FLAC]/03 Title.mp3", "Artist - Title.mp3"… The first folder is the
    /// library's own (Téléchargements, Partages…): never an album or an artist.
    public static func fromPath(_ relativePath: String) -> TrackTags {
        var tags = TrackTags()
        let parts = relativePath.split(separator: "/").map(String.init)
        guard let file = parts.last else { return tags }
        var stem = (file as NSString).deletingPathExtension
        if let (number, rest) = leadingNumber(stem) {
            // "101" on a multi-disc album: disc 1, track 01.
            if number >= 100, number < 1000 {
                tags.discNumber = number / 100
                tags.trackNumber = number % 100
            } else {
                tags.trackNumber = number
            }
            stem = rest
        }
        if let dash = stem.range(of: " - ") {
            tags.artist = String(stem[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            stem = String(stem[dash.upperBound...])
        }
        tags.title = stem.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: " ")

        let folders = Array(parts.dropLast().dropFirst())
        if var album = folders.last {
            if let (cleaned, year) = stripYear(album) {
                album = cleaned
                tags.year = year
            }
            album = stripQualityTags(album)
            if let dash = album.range(of: " - ") {
                // "Artist - Album": the artist, unless the year came first ("2001 - Discovery").
                let left = String(album[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(album[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
                if let y = Int(left), (1900...2100).contains(y) {
                    tags.year = tags.year ?? y
                    album = right
                } else {
                    tags.albumArtist = left
                    album = right
                }
            }
            if let (cleaned, year) = stripYear(album) {
                album = cleaned
                tags.year = tags.year ?? year
            }
            tags.album = album
        }
        if tags.albumArtist == nil, folders.count >= 2 {
            tags.albumArtist = stripQualityTags(folders[folders.count - 2])
        }
        if tags.artist == nil { tags.artist = tags.albumArtist }
        return tags
    }

    static func leadingNumber(_ s: String) -> (Int, String)? {
        let scalars = Array(s)
        var i = 0
        while i < scalars.count, i < 3, scalars[i].isASCII, scalars[i].isNumber { i += 1 }
        guard i > 0, i < scalars.count, let n = Int(String(scalars[0..<i])) else { return nil }
        var j = i
        while j < scalars.count, " .-_)".contains(scalars[j]) { j += 1 }
        // "1979 Something" or "45" alone are titles, not track numbers.
        guard j > i, j < scalars.count else { return nil }
        return (n, String(scalars[j...]))
    }

    static func stripYear(_ s: String) -> (String, Int)? {
        for (open, close) in [("(", ")"), ("[", "]")] {
            guard let o = s.range(of: open, options: .backwards), let c = s.range(of: close, options: .backwards), o.upperBound <= c.lowerBound else { continue }
            let inside = s[o.upperBound..<c.lowerBound]
            if inside.count == 4, let y = Int(inside), (1900...2100).contains(y) {
                let cleaned = (String(s[..<o.lowerBound]) + String(s[c.upperBound...])).trimmingCharacters(in: .whitespaces)
                return (cleaned, y)
            }
        }
        return nil
    }

    /// "Album [FLAC]", "Album (320)", "Album {24-96}" → "Album".
    static func stripQualityTags(_ s: String) -> String {
        var out = s
        let markers = ["flac", "mp3", "320", "v0", "v2", "24", "16", "web", "cd", "lossless", "hi-res", "hires", "khz", "bit", "aac", "alac"]
        for (open, close) in [("[", "]"), ("(", ")"), ("{", "}")] {
            while let o = out.range(of: open, options: .backwards), let c = out.range(of: close, options: .backwards), o.upperBound <= c.lowerBound {
                let inside = out[o.upperBound..<c.lowerBound].lowercased()
                guard markers.contains(where: { inside.contains($0) }) else { break }
                out.removeSubrange(o.lowerBound..<c.upperBound)
                out = out.trimmingCharacters(in: .whitespaces)
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// "3/12" → 3.
    static func number(_ s: String?) -> Int? {
        guard let s else { return nil }
        let head = s.split(separator: "/").first.map(String.init) ?? s
        return Int(head.trimmingCharacters(in: .whitespaces))
    }

    static func yearOf(_ s: String?) -> Int? {
        guard let s, s.count >= 4, let y = Int(s.prefix(4)), (1000...2999).contains(y) else { return nil }
        return y
    }

    // MARK: AVFoundation

    static func avFoundationTags(_ url: URL) async -> TrackTags {
        var tags = TrackTags()
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            tags.duration = duration.seconds
        }
        let items = ((try? await asset.load(.metadata)) ?? []) + ((try? await asset.load(.commonMetadata)) ?? [])
        for item in items {
            let key = item.commonKey?.rawValue ?? ""
            let id = item.identifier?.rawValue ?? ""
            let string = try? await item.load(.stringValue)
            switch (key, id) {
            case ("title", _), (_, "id3/TIT2"), (_, "itsk/%A9nam"): tags.title = tags.title ?? string
            case ("artist", _), (_, "id3/TPE1"), (_, "itsk/%A9ART"): tags.artist = tags.artist ?? string
            case ("albumName", _), (_, "id3/TALB"), (_, "itsk/%A9alb"): tags.album = tags.album ?? string
            case (_, "id3/TPE2"), (_, "itsk/aART"): tags.albumArtist = tags.albumArtist ?? string
            case (_, "id3/TCON"), (_, "itsk/%A9gen"): tags.genre = tags.genre ?? string
            case (_, "id3/TYER"), (_, "id3/TDRC"), (_, "itsk/%A9day"), ("creationDate", _): tags.year = tags.year ?? yearOf(string)
            case (_, "id3/TRCK"): tags.trackNumber = tags.trackNumber ?? number(string)
            case (_, "id3/TPOS"): tags.discNumber = tags.discNumber ?? number(string)
            case (_, "itsk/trkn"), (_, "itsk/disk"):
                // iTunes: two bytes padding, then the number (big-endian).
                if let data = try? await item.load(.dataValue), data.count >= 4 {
                    let n = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
                    if id == "itsk/trkn" { tags.trackNumber = tags.trackNumber ?? (n > 0 ? n : nil) } else { tags.discNumber = tags.discNumber ?? (n > 0 ? n : nil) }
                }
            case ("artwork", _), (_, "id3/APIC"), (_, "itsk/covr"):
                if tags.picture == nil, let data = try? await item.load(.dataValue), !data.isEmpty { tags.picture = data }
            default: break
            }
        }
        return tags
    }
}

/// FLAC metadata blocks (https://xiph.org/flac/format.html): STREAMINFO, VORBIS_COMMENT, PICTURE.
public enum FLAC {
    public enum Failure: Error { case notFLAC, truncated }

    public static func read(_ url: URL) throws -> TrackTags {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        func read(_ n: Int) throws -> Data {
            guard n >= 0, n <= 32 << 20, let d = try handle.read(upToCount: n), d.count == n else { throw Failure.truncated }
            return d
        }
        var magic = try read(4)
        // An ID3v2 tag before "fLaC" (some taggers add one): skip it.
        if magic.starts(with: Data("ID3".utf8)) {
            let rest = try read(6)
            let size = rest.suffix(4).reduce(0) { $0 << 7 | Int($1 & 0x7f) }
            let footer = rest[rest.startIndex + 1] & 0x10 != 0 ? 10 : 0
            try handle.seek(toOffset: UInt64(10 + size + footer))
            magic = try read(4)
        }
        guard magic == Data("fLaC".utf8) else { throw Failure.notFLAC }
        var tags = TrackTags()
        var bestPictureType: UInt32?
        var last = false
        var blocks = 0
        while !last, blocks < 128 {
            blocks += 1
            let header = try read(4)
            last = header[0] & 0x80 != 0
            let type = header[0] & 0x7f
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            switch type {
            case 0:
                let b = try read(length)
                guard b.count >= 18 else { break }
                let x = [UInt8](b)
                let sampleRate = Int(x[10]) << 12 | Int(x[11]) << 4 | Int(x[12]) >> 4
                let bits = ((Int(x[12]) & 1) << 4 | Int(x[13]) >> 4) + 1
                let total = (UInt64(x[13]) & 0x0f) << 32 | UInt64(x[14]) << 24 | UInt64(x[15]) << 16 | UInt64(x[16]) << 8 | UInt64(x[17])
                if sampleRate > 0 {
                    tags.sampleRate = sampleRate
                    tags.bitDepth = bits
                    if total > 0 { tags.duration = Double(total) / Double(sampleRate) }
                }
            case 4:
                parseVorbisComment(try read(length), into: &tags)
            case 6:
                let b = try read(length)
                if let (pictureType, data) = parsePicture(b), bestPictureType != 3 {
                    // The front cover (type 3) wins over any other picture.
                    if bestPictureType == nil || pictureType == 3 {
                        tags.picture = data
                        bestPictureType = pictureType
                    }
                }
            default:
                try handle.seek(toOffset: try handle.offset() + UInt64(length))
            }
        }
        return tags
    }

    static func parseVorbisComment(_ b: Data, into tags: inout TrackTags) {
        var r = LittleReader(b)
        guard let vendorLength = r.u32(), r.skip(Int(vendorLength)), let count = r.u32() else { return }
        for _ in 0..<min(Int(count), 10_000) {
            guard let length = r.u32(), let raw = r.bytes(Int(length)) else { return }
            let entry = String(decoding: raw, as: UTF8.self)
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<eq].uppercased()
            let value = String(entry[entry.index(after: eq)...])
            switch key {
            case "TITLE": tags.title = tags.title ?? value
            case "ARTIST": tags.artist = tags.artist ?? value
            case "ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST": tags.albumArtist = tags.albumArtist ?? value
            case "ALBUM": tags.album = tags.album ?? value
            case "TRACKNUMBER": tags.trackNumber = tags.trackNumber ?? Metadata.number(value)
            case "DISCNUMBER": tags.discNumber = tags.discNumber ?? Metadata.number(value)
            case "DATE", "YEAR", "ORIGINALDATE": tags.year = tags.year ?? Metadata.yearOf(value)
            case "GENRE": tags.genre = tags.genre ?? value
            default: break
            }
        }
    }

    static func parsePicture(_ b: Data) -> (UInt32, Data)? {
        var r = BigReader(b)
        guard let type = r.u32(), let mimeLength = r.u32(), r.skip(Int(mimeLength)), let descLength = r.u32(), r.skip(Int(descLength)),
              r.skip(16), let length = r.u32(), let data = r.bytes(Int(length)), !data.isEmpty else { return nil }
        return (type, data)
    }
}

struct LittleReader {
    let d: [UInt8]
    var i = 0
    init(_ data: Data) { d = [UInt8](data) }
    mutating func u32() -> UInt32? {
        guard i + 4 <= d.count else { return nil }
        defer { i += 4 }
        return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
    }
    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, i + n <= d.count else { return false }
        i += n
        return true
    }
    mutating func bytes(_ n: Int) -> Data? {
        guard n >= 0, i + n <= d.count else { return nil }
        defer { i += n }
        return Data(d[i..<(i + n)])
    }
}

struct BigReader {
    let d: [UInt8]
    var i = 0
    init(_ data: Data) { d = [UInt8](data) }
    mutating func u32() -> UInt32? {
        guard i + 4 <= d.count else { return nil }
        defer { i += 4 }
        return UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
    }
    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, i + n <= d.count else { return false }
        i += n
        return true
    }
    mutating func bytes(_ n: Int) -> Data? {
        guard n >= 0, i + n <= d.count else { return nil }
        defer { i += n }
        return Data(d[i..<(i + n)])
    }
}

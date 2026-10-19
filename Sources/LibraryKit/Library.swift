// Scanning the music on the iPad, album covers, and keeping the library on disk.

import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum LibraryScanner {
    /// Every playable file under `root` (hidden files, partial downloads and the cover cache left
    /// out). Files unchanged since `previous` keep their entry as is; the others are read again.
    /// Covers go to `artwork` (see ``ArtworkCache``).
    public static func scan(root: URL, previous: [String: Track], artwork: URL, now: Date = Date()) async -> [Track] {
        let found = playableFiles(under: root, now: now)
        var out: [Track] = []
        var toRead: [(URL, String, UInt64, Date)] = []
        for item in found {
            if let old = previous[item.1], old.fileSize == item.2, abs(old.modified.timeIntervalSince(item.3)) < 1 {
                out.append(old)
            } else {
                toRead.append(item)
            }
        }
        // A few files at a time: reading tags is mostly waiting on storage.
        await withTaskGroup(of: Track.self) { group in
            var next = 0
            func add() {
                guard next < toRead.count else { return }
                let (url, relative, size, modified) = toRead[next]
                let addedAt = previous[relative]?.addedAt ?? now
                next += 1
                group.addTask { await makeTrack(url: url, relative: relative, size: size, modified: modified, addedAt: addedAt, artwork: artwork) }
            }
            for _ in 0..<4 { add() }
            for await track in group {
                out.append(track)
                add()
            }
        }
        // An album's tracks are read in parallel: those read before its cover was stored get it now.
        for i in out.indices where out[i].artworkKey == nil {
            let key = ArtworkCache.key(for: out[i].albumKey)
            if ArtworkCache.exists(key, in: artwork) { out[i].artworkKey = key }
        }
        return out
    }

    /// (url, path relative to `root`, size, modification date) of every playable file.
    static func playableFiles(under root: URL, now: Date) -> [(URL, String, UInt64, Date)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        var found: [(URL, String, UInt64, Date)] = []
        for case let url as URL in walker {
            guard Metadata.playableExtensions.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(base + "/") else { continue }
            found.append((url, String(path.dropFirst(base.count + 1)), UInt64(v.fileSize ?? 0), v.contentModificationDate ?? now))
        }
        return found
    }

    static func makeTrack(url: URL, relative: String, size: UInt64, modified: Date, addedAt: Date, artwork: URL) async -> Track {
        let tags = await Metadata.read(url, relativePath: relative)
        var track = Track(id: relative, title: nonEmpty(tags.title) ?? (url.deletingPathExtension().lastPathComponent),
                          artist: nonEmpty(tags.artist), albumArtist: nonEmpty(tags.albumArtist), album: nonEmpty(tags.album),
                          trackNumber: tags.trackNumber, discNumber: tags.discNumber, year: tags.year, genre: nonEmpty(tags.genre),
                          duration: tags.duration ?? 0, fileSize: size, modified: modified, addedAt: addedAt,
                          sampleRate: tags.sampleRate, bitDepth: tags.bitDepth)
        let key = ArtworkCache.key(for: track.albumKey)
        if ArtworkCache.exists(key, in: artwork) {
            track.artworkKey = key
        } else if let picture = tags.picture ?? folderImage(near: url), ArtworkCache.store(picture, key: key, in: artwork) {
            track.artworkKey = key
        }
        return track
    }

    /// cover.jpg, folder.jpg, front.png… next to the file.
    static func folderImage(near url: URL) -> Data? {
        let folder = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let images = names.filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
        let preferred = ["cover", "folder", "front", "album", "artwork"]
        let pick = images.first { name in preferred.contains((name as NSString).deletingPathExtension.lowercased()) } ?? images.first
        return pick.flatMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
    }
}

/// Album covers, shrunk once to 600 px JPEGs named by a hash of the album.
public enum ArtworkCache {
    public static func key(for albumKey: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in albumKey.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    public static func url(_ key: String, in folder: URL) -> URL {
        folder.appendingPathComponent(key).appendingPathExtension("jpg")
    }

    static func exists(_ key: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(key, in: folder).path)
    }

    @discardableResult
    static func store(_ data: Data, key: String, in folder: URL) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 600,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = url(key, in: folder)
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

/// The library's files: tracks, listening stats, playlists and artist groups, as JSON.
public struct LibraryFiles {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public var artwork: URL { folder.appendingPathComponent("Pochettes", isDirectory: true) }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    public func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func save<T: Encodable>(_ value: T, _ name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(name), options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

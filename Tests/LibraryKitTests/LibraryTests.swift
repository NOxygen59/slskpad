import XCTest
@testable import LibraryKit

/// A FLAC file's metadata blocks (no audio frames: the tags are all a reader needs).
func makeFLAC(comments: [String], picture: Data? = nil, sampleRate: Int = 44100, bits: Int = 16, samples: UInt64 = 44100 * 215) -> Data {
    func be24(_ n: Int) -> [UInt8] { [UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    func be32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    func le32(_ n: Int) -> [UInt8] { [UInt8(n & 0xff), UInt8(n >> 8 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 24 & 0xff)] }
    var out = Data("fLaC".utf8)
    var info = [UInt8](repeating: 0, count: 34)
    info[10] = UInt8(sampleRate >> 12 & 0xff)
    info[11] = UInt8(sampleRate >> 4 & 0xff)
    info[12] = UInt8((sampleRate & 0x0f) << 4 | (1 << 1) | ((bits - 1) >> 4 & 1))
    info[13] = UInt8(((bits - 1) & 0x0f) << 4 | Int(samples >> 32 & 0x0f))
    info[14] = UInt8(samples >> 24 & 0xff)
    info[15] = UInt8(samples >> 16 & 0xff)
    info[16] = UInt8(samples >> 8 & 0xff)
    info[17] = UInt8(samples & 0xff)
    out.append(contentsOf: [0] + be24(34) + info)
    var vc = Data(le32(6) + Array("tester".utf8) + le32(comments.count))
    for c in comments { vc.append(contentsOf: le32(c.utf8.count) + Array(c.utf8)) }
    out.append(contentsOf: [picture == nil ? 0x84 : 0x04] + be24(vc.count))
    out.append(vc)
    if let picture {
        var pic = Data(be32(3) + be32(10) + Array("image/jpeg".utf8) + be32(0) + be32(500) + be32(500) + be32(24) + be32(0) + be32(picture.count))
        pic.append(picture)
        out.append(contentsOf: [0x86] + be24(pic.count))
        out.append(pic)
    }
    return out
}

final class MetadataTests: XCTestCase {
    func testFLACTagsPictureAndDuration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("x.flac")
        try makeFLAC(comments: ["TITLE=Digital Love", "ARTIST=Daft Punk", "ALBUMARTIST=Daft Punk", "ALBUM=Discovery", "TRACKNUMBER=3/14", "DISCNUMBER=1", "DATE=2001-03-12", "GENRE=House"],
                     picture: Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]), sampleRate: 96000, bits: 24, samples: 96000 * 301).write(to: url)
        let tags = try FLAC.read(url)
        XCTAssertEqual(tags.title, "Digital Love")
        XCTAssertEqual(tags.artist, "Daft Punk")
        XCTAssertEqual(tags.albumArtist, "Daft Punk")
        XCTAssertEqual(tags.album, "Discovery")
        XCTAssertEqual(tags.trackNumber, 3)
        XCTAssertEqual(tags.discNumber, 1)
        XCTAssertEqual(tags.year, 2001)
        XCTAssertEqual(tags.genre, "House")
        XCTAssertEqual(tags.sampleRate, 96000)
        XCTAssertEqual(tags.bitDepth, 24)
        XCTAssertEqual(tags.duration ?? 0, 301, accuracy: 0.001)
        XCTAssertEqual(tags.picture, Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]))
    }

    func testNotFLACAndTruncatedFilesAreRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.flac"), b = dir.appendingPathComponent("b.flac")
        try Data("RIFF....".utf8).write(to: a)
        try makeFLAC(comments: ["TITLE=x"]).prefix(30).write(to: b)
        XCTAssertThrowsError(try FLAC.read(a))
        XCTAssertThrowsError(try FLAC.read(b))
    }

    func testNamesFillTheGaps() {
        var t = Metadata.fromPath("Téléchargements/Discovery (2001) [FLAC 24-96]/03 - Digital Love.flac")
        XCTAssertEqual(t.title, "Digital Love")
        XCTAssertEqual(t.trackNumber, 3)
        XCTAssertEqual(t.album, "Discovery")
        XCTAssertEqual(t.year, 2001)

        // The library's own folder is no artist.
        XCTAssertNil(t.albumArtist)

        t = Metadata.fromPath("Partages/Air/Moon Safari/02 Sexy Boy.mp3")
        XCTAssertEqual(t.album, "Moon Safari")
        XCTAssertEqual(t.albumArtist, "Air")
        XCTAssertEqual(t.title, "Sexy Boy")

        t = Metadata.fromPath("Téléchargements/Daft Punk - Homework/Da Funk.mp3")
        XCTAssertEqual(t.albumArtist, "Daft Punk")
        XCTAssertEqual(t.album, "Homework")
        XCTAssertNil(t.trackNumber)

        t = Metadata.fromPath("Téléchargements/2001 - Discovery/Aphex Twin - Xtal.mp3")
        XCTAssertEqual(t.artist, "Aphex Twin")
        XCTAssertEqual(t.title, "Xtal")
        XCTAssertEqual(t.album, "Discovery")
        XCTAssertEqual(t.year, 2001)

        t = Metadata.fromPath("Musique/Album/203 Track.flac")
        XCTAssertEqual(t.discNumber, 2)
        XCTAssertEqual(t.trackNumber, 3)

        // A year-looking title is a title.
        t = Metadata.fromPath("Musique/Album/1979.mp3")
        XCTAssertEqual(t.title, "1979")
        XCTAssertNil(t.trackNumber)
    }

    func testScannerReadsTagsKeepsUnchangedFilesAndCachesCovers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let album = root.appendingPathComponent("Téléchargements/Discovery")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A real 2×2 PNG for the cover.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANBgEBAgSVjgAAAABJRU5ErkJggg==")!
        try makeFLAC(comments: ["TITLE=One More Time", "ARTIST=Daft Punk", "ALBUM=Discovery", "TRACKNUMBER=1"], picture: png).write(to: album.appendingPathComponent("01.flac"))
        try makeFLAC(comments: ["TITLE=Aerodynamic", "ARTIST=Daft Punk", "ALBUM=Discovery", "TRACKNUMBER=2"]).write(to: album.appendingPathComponent("02.flac"))
        try Data("not audio".utf8).write(to: album.appendingPathComponent("notes.txt"))
        let artwork = root.appendingPathComponent(".cache")

        let first = await LibraryScanner.scan(root: root, previous: [:], artwork: artwork)
        XCTAssertEqual(first.count, 2)
        let one = try XCTUnwrap(first.first { $0.title == "One More Time" })
        XCTAssertEqual(one.id, "Téléchargements/Discovery/01.flac")
        XCTAssertEqual(one.displayArtist, "Daft Punk")
        XCTAssertEqual(one.trackNumber, 1)
        let key = try XCTUnwrap(one.artworkKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ArtworkCache.url(key, in: artwork).path))
        // Same album, same cover.
        XCTAssertEqual(first.first { $0.title == "Aerodynamic" }?.artworkKey, key)

        // Unchanged files keep their entry (and when they were added).
        var previous = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })
        previous[one.id]?.addedAt = Date(timeIntervalSince1970: 1000)
        let second = await LibraryScanner.scan(root: root, previous: previous, artwork: artwork)
        XCTAssertEqual(second.first { $0.id == one.id }?.addedAt, Date(timeIntervalSince1970: 1000))
    }
}

/// A fixed sequence, so shuffles are reproducible.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

final class PlayQueueTests: XCTestCase {
    let ids = ["a", "b", "c", "d", "e"]

    func testPlaysInOrderThenStopsOrRepeats() {
        var q = PlayQueue()
        q.start(ids, at: 3)
        XCTAssertEqual(q.current, "d")
        XCTAssertEqual(q.next(automatic: true), "e")
        XCTAssertNil(q.next(automatic: true))
        q.repeatMode = .all
        XCTAssertEqual(q.next(automatic: true), "a")
        XCTAssertEqual(q.previous(), "e")
        q.repeatMode = .one
        XCTAssertEqual(q.next(automatic: true), "e", "repeat one replays when a track ends")
        XCTAssertEqual(q.next(automatic: false), "a", "but the next button still moves on")
    }

    func testShuffleKeepsTheCurrentTrackAndUnshuffleRestoresOrder() {
        var rng = SeededRandom(state: 42)
        var q = PlayQueue()
        q.start(ids, at: 2, shuffle: true, using: &rng)
        XCTAssertEqual(q.current, "c")
        XCTAssertEqual(q.index, 0)
        XCTAssertEqual(Set(q.items), Set(ids))
        XCTAssertNotEqual(q.items, ["c", "a", "b", "d", "e"])
        q.next(automatic: false)
        let playing = q.current
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(q.items, ids)
        XCTAssertEqual(q.current, playing)
    }

    func testPlayNextAppendMoveAndRemove() {
        var q = PlayQueue()
        q.start(ids, at: 1)
        q.playNext(["x"])
        XCTAssertEqual(q.items, ["a", "b", "x", "c", "d", "e"])
        q.append(["y"])
        XCTAssertEqual(Array(q.upcoming), ["x", "c", "d", "e", "y"])
        // Move "e" (4… index 5) before "x" (index 2): the current track stays current.
        q.move(fromOffsets: IndexSet(integer: 5), toOffset: 2)
        XCTAssertEqual(q.items, ["a", "b", "e", "x", "c", "d", "y"])
        XCTAssertEqual(q.current, "b")
        // Move the current track itself.
        q.move(fromOffsets: IndexSet(integer: 1), toOffset: 4)
        XCTAssertEqual(q.current, "b")
        XCTAssertEqual(q.items[q.index ?? -1], "b")
        q.remove(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(q.current, "b")
        q.remove(atOffsets: IndexSet(integer: q.index ?? 0))
        XCTAssertNotNil(q.current)
        q.clearUpcoming()
        XCTAssertTrue(q.upcoming.isEmpty)
    }
}

final class ListTests: XCTestCase {
    func testSmartListsAndGroups() {
        let now = Date()
        let tracks = [
            Track(id: "1.flac", title: "Xtal", artist: "Aphex Twin", album: "SAW", addedAt: now.addingTimeInterval(-86_400)),
            Track(id: "2.mp3", title: "Da Funk", artist: "Daft Punk", album: "Homework", addedAt: now.addingTimeInterval(-60 * 86_400)),
            Track(id: "3.mp3", title: "Sexy Boy", artist: "Air", album: "Moon Safari", addedAt: now),
        ]
        var stats: [String: TrackStats] = [:]
        stats["2.mp3", default: TrackStats()].playCount = 5
        stats["2.mp3"]?.favorite = true
        stats["3.mp3", default: TrackStats()].playCount = 1
        XCTAssertEqual(SmartList.favorites.tracks(from: tracks, stats: stats, now: now).map(\.id), ["2.mp3"])
        XCTAssertEqual(SmartList.recentlyAdded.tracks(from: tracks, stats: stats, now: now).map(\.id), ["3.mp3", "1.flac"])
        XCTAssertEqual(SmartList.mostPlayed.tracks(from: tracks, stats: stats, now: now).map(\.id), ["2.mp3", "3.mp3"])
        XCTAssertEqual(SmartList.neverPlayed.tracks(from: tracks, stats: stats, now: now).map(\.id), ["1.flac"])
        XCTAssertEqual(SmartList.lossless.tracks(from: tracks, stats: stats, now: now).map(\.id), ["1.flac"])

        let frenchTouch = ArtistGroup(name: "French touch", artists: ["Daft Punk", "air"])
        XCTAssertEqual(tracks.filter(frenchTouch.contains).map(\.id), ["2.mp3", "3.mp3"])
    }
}

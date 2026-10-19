// The music on this iPad (downloads, shares, imported files): tracks, albums, artists, playlists,
// artist groups and listening stats, kept on disk.

import Foundation
import SwiftUI
import UIKit

struct AlbumSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let year: Int?
    let artworkKey: String?
    let trackIDs: [String]
    let addedAt: Date
}

struct ArtistSummary: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let albumCount: Int
    let trackCount: Int
    let artworkKey: String?
}

@MainActor
final class MusicLibrary: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var stats: [String: TrackStats] = [:]
    @Published var playlists: [Playlist] = [] { didSet { files.save(playlists, "playlists.json") } }
    @Published var groups: [ArtistGroup] = [] { didSet { files.save(groups, "groupes.json") } }
    @Published private(set) var albums: [AlbumSummary] = []
    @Published private(set) var artists: [ArtistSummary] = []
    @Published private(set) var scanning = false

    private(set) var byID: [String: Track] = [:]
    let files = LibraryFiles(folder: Folders.support.appendingPathComponent("Bibliothèque", isDirectory: true))
    private var rescanTask: Task<Void, Never>?
    private var imageCache = NSCache<NSString, UIImage>()

    /// Where imported music goes (Files › On My iPad › Slskpad › Musique).
    nonisolated static var importFolder: URL { Folders.documents.appendingPathComponent("Musique", isDirectory: true) }

    init() {
        try? FileManager.default.createDirectory(at: Self.importFolder, withIntermediateDirectories: true)
        tracks = files.load([Track].self, "morceaux.json") ?? []
        stats = files.load([String: TrackStats].self, "ecoutes.json") ?? [:]
        playlists = files.load([Playlist].self, "playlists.json") ?? []
        groups = files.load([ArtistGroup].self, "groupes.json") ?? []
        rebuild()
        rescan()
    }

    // MARK: Scanning

    func rescan() {
        rescanTask?.cancel()
        rescanTask = Task {
            scanning = true
            let previous = byID
            let artwork = files.artwork
            let found = await LibraryScanner.scan(root: Folders.documents, previous: previous, artwork: artwork)
            guard !Task.isCancelled else { return }
            tracks = found
            rebuild()
            files.save(tracks, "morceaux.json")
            scanning = false
        }
    }

    /// After downloads: a short pause lets several finish before one scan.
    func rescanSoon() {
        rescanTask?.cancel()
        rescanTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            rescan()
        }
    }

    private func rebuild() {
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byAlbum = Dictionary(grouping: tracks, by: \.albumKey)
        albums = byAlbum.map { key, list in
            let sorted = list.sorted(by: Track.albumOrder)
            let first = sorted[0]
            return AlbumSummary(id: key, title: first.displayAlbum, artist: first.displayArtist, year: list.compactMap(\.year).first,
                                artworkKey: list.compactMap(\.artworkKey).first, trackIDs: sorted.map(\.id),
                                addedAt: list.map(\.addedAt).max() ?? Date())
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let byArtist = Dictionary(grouping: tracks, by: \.displayArtist)
        artists = byArtist.map { name, list in
            ArtistSummary(name: name, albumCount: Set(list.map(\.albumKey)).count, trackCount: list.count, artworkKey: list.compactMap(\.artworkKey).first)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Lookups

    func track(_ id: String) -> Track? { byID[id] }
    func tracks(_ ids: [String]) -> [Track] { ids.compactMap { byID[$0] } }
    func url(for track: Track) -> URL { Folders.documents.appendingPathComponent(track.id) }

    func album(_ id: String) -> AlbumSummary? { albums.first { $0.id == id } }

    func tracks(ofArtist name: String) -> [Track] {
        tracks.filter { $0.displayArtist == name || $0.trackArtist == name }.sorted { a, b in
            if a.displayAlbum != b.displayAlbum { return a.displayAlbum.localizedStandardCompare(b.displayAlbum) == .orderedAscending }
            return Track.albumOrder(a, b)
        }
    }

    func albums(ofArtist name: String) -> [AlbumSummary] {
        albums.filter { $0.artist == name }.sorted { ($0.year ?? 0, $0.title) < ($1.year ?? 0, $1.title) }
    }

    func tracks(of group: ArtistGroup) -> [Track] {
        tracks.filter(group.contains).sorted { a, b in
            if a.displayArtist != b.displayArtist { return a.displayArtist.localizedStandardCompare(b.displayArtist) == .orderedAscending }
            if a.displayAlbum != b.displayAlbum { return a.displayAlbum.localizedStandardCompare(b.displayAlbum) == .orderedAscending }
            return Track.albumOrder(a, b)
        }
    }

    func tracks(of list: SmartList) -> [Track] { list.tracks(from: tracks, stats: stats) }

    func search(_ text: String) -> [Track] {
        let words = text.lowercased().split(separator: " ")
        guard !words.isEmpty else { return tracks }
        return tracks.filter { t in
            let hay = "\(t.title) \(t.trackArtist) \(t.displayArtist) \(t.displayAlbum) \(t.genre ?? "")".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    func image(_ key: String?) -> UIImage? {
        guard let key else { return nil }
        if let cached = imageCache.object(forKey: key as NSString) { return cached }
        guard let image = UIImage(contentsOfFile: ArtworkCache.url(key, in: files.artwork).path) else { return nil }
        imageCache.setObject(image, forKey: key as NSString)
        return image
    }

    // MARK: Stats

    func isFavorite(_ id: String) -> Bool { stats[id]?.favorite == true }

    func toggleFavorite(_ id: String) {
        stats[id, default: TrackStats()].favorite.toggle()
        saveStats()
    }

    func rate(_ id: String, _ stars: Int) {
        stats[id, default: TrackStats()].rating = min(max(stars, 0), 5)
        saveStats()
    }

    func recordPlay(_ id: String) {
        stats[id, default: TrackStats()].playCount += 1
        stats[id]?.lastPlayed = Date()
        saveStats()
    }

    func recordSkip(_ id: String) {
        stats[id, default: TrackStats()].skipCount += 1
        saveStats()
    }

    private func saveStats() { files.save(stats, "ecoutes.json") }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(_ name: String, with ids: [String] = []) -> Playlist {
        let p = Playlist(name: name.isEmpty ? "Nouvelle playlist" : name, trackIDs: ids)
        playlists.append(p)
        return p
    }

    func add(_ ids: [String], to playlist: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[i].trackIDs.append(contentsOf: ids)
        playlists[i].updated = Date()
    }

    func rename(_ playlist: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }), !name.isEmpty else { return }
        playlists[i].name = name
    }

    func remove(at offsets: IndexSet, from playlist: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[i].trackIDs.remove(atOffsets: offsets)
        playlists[i].updated = Date()
    }

    func move(from source: IndexSet, to destination: Int, in playlist: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[i].trackIDs.move(fromOffsets: source, toOffset: destination)
        playlists[i].updated = Date()
    }

    func duplicate(_ playlist: UUID) {
        guard let p = playlists.first(where: { $0.id == playlist }) else { return }
        createPlaylist(p.name + " (copie)", with: p.trackIDs)
    }

    func deletePlaylist(_ playlist: UUID) {
        playlists.removeAll { $0.id == playlist }
    }

    // MARK: Artist groups

    @discardableResult
    func createGroup(_ name: String, artists: [String], symbol: String) -> ArtistGroup {
        let g = ArtistGroup(name: name.isEmpty ? "Nouveau groupe" : name, artists: artists, symbol: symbol.isEmpty ? "🎧" : symbol)
        groups.append(g)
        return g
    }

    func updateGroup(_ group: ArtistGroup) {
        guard let i = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[i] = group
    }

    func add(artist: String, to group: UUID) {
        guard let i = groups.firstIndex(where: { $0.id == group }), !groups[i].artists.contains(artist) else { return }
        groups[i].artists.append(artist)
    }

    func deleteGroup(_ group: UUID) {
        groups.removeAll { $0.id == group }
    }

    // MARK: Files

    /// Copies music picked in Files into the Musique folder.
    func importFiles(_ urls: [URL]) {
        Task.detached(priority: .utility) {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try? FileManager.default.copyItem(at: url, to: MusicLibrary.importFolder.appendingPathComponent(url.lastPathComponent))
            }
            await self.rescan()
        }
    }

    func deleteFile(_ id: String) {
        guard let t = byID[id] else { return }
        try? FileManager.default.removeItem(at: url(for: t))
        tracks.removeAll { $0.id == id }
        for i in playlists.indices { playlists[i].trackIDs.removeAll { $0 == id } }
        stats[id] = nil
        rebuild()
        files.save(tracks, "morceaux.json")
        saveStats()
    }
}

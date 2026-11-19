// The music library: tracks, albums, artists, artist groups and playlists.

import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @State private var tab = Tab.albums
    @State private var filter = ""
    @State private var importing = false

    enum Tab: String, CaseIterable, Identifiable {
        case tracks = "Titres", albums = "Albums", artists = "Artistes", groups = "Groupes", playlists = "Playlists"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Vue", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            Group {
                if library.tracks.isEmpty && !library.scanning {
                    EmptyLibraryView(importing: $importing)
                } else {
                    switch tab {
                    case .tracks: TrackListView(tracks: filtered(library.tracks).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }, sortable: true)
                    case .albums: AlbumGridView(albums: library.albums.filter { matches("\($0.title) \($0.artist)") })
                    case .artists: ArtistListView(artists: library.artists.filter { matches($0.name) })
                    case .groups: GroupListView()
                    case .playlists: PlaylistListView()
                    }
                }
            }
        }
        .searchable(text: $filter, prompt: "Titre, artiste, album…")
        .navigationTitle("Bibliothèque")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if library.scanning { ProgressView() }
                Button { player.play(library.tracks.map(\.id), shuffle: true) } label: { Label("Tout en aléatoire", systemImage: "shuffle") }
                    .disabled(library.tracks.isEmpty)
                Menu {
                    Button { importing = true } label: { Label("Importer des fichiers…", systemImage: "square.and.arrow.down") }
                    Button { library.rescan() } label: { Label("Réanalyser la bibliothèque", systemImage: "arrow.clockwise") }
                } label: { Label("Plus", systemImage: "ellipsis.circle") }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { library.importFiles(urls) }
        }
    }

    private func matches(_ text: String) -> Bool {
        filter.isEmpty || filter.lowercased().split(separator: " ").allSatisfy { text.lowercased().contains($0) }
    }

    private func filtered(_ tracks: [Track]) -> [Track] {
        filter.isEmpty ? tracks : library.search(filter)
    }
}

struct EmptyLibraryView: View {
    @Binding var importing: Bool

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "music.note.house").font(.system(size: 54)).foregroundStyle(.secondary)
            Text("Votre bibliothèque est vide").font(.title2.bold())
            Text("Les morceaux téléchargés (MP3, FLAC, AAC, ALAC, WAV, AIFF) arrivent ici tout seuls. Vous pouvez aussi importer des fichiers depuis l'app Fichiers.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button { importing = true } label: { Label("Importer des fichiers", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

// MARK: Tracks

struct Artwork: View {
    @EnvironmentObject var library: MusicLibrary
    let key: String?
    var size: CGFloat = 44
    var corner: CGFloat = 6

    var body: some View {
        Group {
            if let image = library.image(key) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.indigo.opacity(0.7), .purple.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

struct TrackListView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    let tracks: [Track]
    var sortable = false
    var showArtwork = true
    var numbered = false
    @State private var sort = Sort.title

    enum Sort: String, CaseIterable, Identifiable {
        case title = "Titre", artist = "Artiste", album = "Album", added = "Ajout récent", plays = "Plus écoutés", duration = "Durée"
        var id: String { rawValue }
    }

    var body: some View {
        List {
            if sortable {
                Picker("Trier par", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
            }
            ForEach(Array(sorted.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, number: numbered ? track.trackNumber : nil, showArtwork: showArtwork)
                    .contentShape(Rectangle())
                    .onTapGesture { player.play(sorted.map(\.id), at: index) }
                    .contextMenu { TrackMenu(track: track) }
                    .swipeActions(edge: .leading) {
                        Button { player.playNext([track.id]) } label: { Label("Ensuite", systemImage: "text.insert") }.tint(.indigo)
                        Button { player.addToQueue([track.id]) } label: { Label("File", systemImage: "text.append") }.tint(.orange)
                    }
                    .swipeActions(edge: .trailing) {
                        Button { library.toggleFavorite(track.id) } label: {
                            Label("Favori", systemImage: library.isFavorite(track.id) ? "heart.slash" : "heart")
                        }.tint(.pink)
                    }
            }
        }
        .listStyle(.plain)
    }

    private var sorted: [Track] {
        guard sortable else { return tracks }
        switch sort {
        case .title: return tracks
        case .artist: return tracks.sorted { ($0.trackArtist, $0.displayAlbum, $0.trackNumber ?? 0) < ($1.trackArtist, $1.displayAlbum, $1.trackNumber ?? 0) }
        case .album: return tracks.sorted { a, b in a.displayAlbum != b.displayAlbum ? a.displayAlbum < b.displayAlbum : Track.albumOrder(a, b) }
        case .added: return tracks.sorted { $0.addedAt > $1.addedAt }
        case .plays: return tracks.sorted { (library.stats[$0.id]?.playCount ?? 0) > (library.stats[$1.id]?.playCount ?? 0) }
        case .duration: return tracks.sorted { $0.duration > $1.duration }
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    let track: Track
    var number: Int?
    var showArtwork = true

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            } else if showArtwork {
                Artwork(key: track.artworkKey)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if player.current?.id == track.id {
                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Color.accentColor).font(.caption)
                    }
                    Text(track.title).lineLimit(1).foregroundStyle(player.current?.id == track.id ? Color.accentColor : .primary)
                }
                Text("\(track.trackArtist) · \(track.displayAlbum)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if library.isFavorite(track.id) { Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption) }
            if track.isLossless {
                Text(track.bitDepth.map { "\($0) bits" } ?? track.fileExtension.uppercased())
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .background(Color.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            }
            Text(Format.duration(UInt32(max(0, track.duration)))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Everything one can do with a track.
struct TrackMenu: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation
    let track: Track

    var body: some View {
        Button { player.play([track.id]) } label: { Label("Lire", systemImage: "play") }
        Button { player.playNext([track.id]) } label: { Label("Lire ensuite", systemImage: "text.insert") }
        Button { player.addToQueue([track.id]) } label: { Label("Ajouter à la file d'attente", systemImage: "text.append") }
        Menu {
            Button { nav.newPlaylistWith = [track.id] } label: { Label("Nouvelle playlist…", systemImage: "plus") }
            ForEach(library.playlists) { p in
                Button(p.name) { library.add([track.id], to: p.id) }
            }
        } label: { Label("Ajouter à une playlist", systemImage: "music.note.list") }
        Button { library.toggleFavorite(track.id) } label: {
            Label(library.isFavorite(track.id) ? "Retirer des favoris" : "Ajouter aux favoris", systemImage: library.isFavorite(track.id) ? "heart.slash" : "heart")
        }
        Menu {
            ForEach(0...5, id: \.self) { n in
                Button(n == 0 ? "Aucune" : String(repeating: "★", count: n)) { library.rate(track.id, n) }
            }
        } label: { Label("Note", systemImage: "star") }
        Divider()
        Button { nav.album = track.albumKey } label: { Label("Voir l'album", systemImage: "square.stack") }
        Button { nav.artist = track.displayArtist } label: { Label("Voir l'artiste", systemImage: "music.mic") }
        ShareButton(url: library.url(for: track)) { Label("Partager le fichier…", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { nav.confirmDelete = track } label: { Label("Supprimer le fichier", systemImage: "trash") }
    }
}

/// Where the library sends the user (album, artist, a new playlist…), from anywhere in it.
@MainActor
final class LibraryNavigation: ObservableObject {
    @Published var album: String?
    @Published var artist: String?
    @Published var newPlaylistWith: [String]?
    @Published var confirmDelete: Track?
}

// MARK: Albums

struct AlbumGridView: View {
    @EnvironmentObject var nav: LibraryNavigation
    @Environment(\.horizontalSizeClass) private var sizeClass
    let albums: [AlbumSummary]

    var body: some View {
        // iPhone: two columns of 150 pt (170 leaves room for only one).
        let size: CGFloat = sizeClass == .compact ? 150 : 170
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: sizeClass == .compact ? 12 : 18)], spacing: 22) {
                ForEach(albums) { album in
                    Button { nav.album = album.id } label: { AlbumCard(album: album, size: size) }
                        .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }
}

struct AlbumCard: View {
    @EnvironmentObject var player: Player
    let album: AlbumSummary
    var size: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(key: album.artworkKey, size: size, corner: 10)
                .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                .overlay(alignment: .bottomTrailing) {
                    Button { player.play(album.trackIDs) } label: {
                        Image(systemName: "play.circle.fill").font(.system(size: 34)).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.45))
                    }
                    .padding(6)
                }
            Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(album.year.map { "\(album.artist) · \($0)" } ?? album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: size)
    }
}

struct AlbumDetailView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation
    let albumID: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if let album = library.album(albumID) {
            let tracks = library.tracks(album.trackIDs)
            let compact = sizeClass == .compact
            List {
                AdaptiveStack(vertical: compact, spacing: compact ? 12 : 20) {
                    Artwork(key: album.artworkKey, size: compact ? 160 : 200, corner: 12).shadow(radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(album.title).font(compact ? .title2.bold() : .title.bold())
                        Button(album.artist) { nav.artist = album.artist }.font(.title3)
                        Text([album.year.map(String.init), "\(tracks.count) morceaux", Format.duration(UInt32(tracks.reduce(0) { $0 + $1.duration }))]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button { player.play(album.trackIDs) } label: { Label("Lire", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                            Button { player.play(album.trackIDs, shuffle: true) } label: { Label("Aléatoire", systemImage: "shuffle") }.buttonStyle(.bordered)
                            Button { player.addToQueue(album.trackIDs) } label: { Image(systemName: "text.append") }.buttonStyle(.bordered)
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .padding(.vertical)
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    TrackRow(track: track, number: track.trackNumber ?? index + 1)
                        .contentShape(Rectangle())
                        .onTapGesture { player.play(album.trackIDs, at: index) }
                        .contextMenu { TrackMenu(track: track) }
                }
            }
            .listStyle(.plain)
            .navigationTitle(album.title)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            Text("Album introuvable").foregroundStyle(.secondary)
        }
    }
}

// MARK: Artists

struct ArtistListView: View {
    @EnvironmentObject var nav: LibraryNavigation
    let artists: [ArtistSummary]

    var body: some View {
        List(artists) { artist in
            Button { nav.artist = artist.name } label: {
                HStack(spacing: 12) {
                    Artwork(key: artist.artworkKey, size: 48, corner: 24)
                    VStack(alignment: .leading) {
                        Text(artist.name).foregroundStyle(.primary)
                        Text("\(artist.albumCount) album\(artist.albumCount > 1 ? "s" : "") · \(artist.trackCount) morceaux").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .contextMenu { ArtistGroupMenu(artist: artist.name) }
        }
        .listStyle(.plain)
    }
}

struct ArtistGroupMenu: View {
    @EnvironmentObject var library: MusicLibrary
    let artist: String

    var body: some View {
        Menu {
            ForEach(library.groups) { g in
                Button("\(g.symbol) \(g.name)") { library.add(artist: artist, to: g.id) }
            }
            Button { library.createGroup(artist, artists: [artist], symbol: "🎧") } label: { Label("Nouveau groupe avec \(artist)", systemImage: "plus") }
        } label: { Label("Ajouter à un groupe", systemImage: "person.3") }
    }
}

struct ArtistDetailView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation
    let name: String

    var body: some View {
        let tracks = library.tracks(ofArtist: name)
        List {
            HStack {
                Button { player.play(tracks) } label: { Label("Tout lire", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                Button { player.play(tracks, shuffle: true) } label: { Label("Aléatoire", systemImage: "shuffle") }.buttonStyle(.bordered)
                Menu { ArtistGroupMenu(artist: name) } label: { Label("Groupe", systemImage: "person.3") }.buttonStyle(.bordered)
            }
            .listRowSeparator(.hidden)
            Section("Albums") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(library.albums(ofArtist: name)) { album in
                            Button { nav.album = album.id } label: { AlbumCard(album: album) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            Section("Morceaux") {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    TrackRow(track: track)
                        .contentShape(Rectangle())
                        .onTapGesture { player.play(tracks.map(\.id), at: index) }
                        .contextMenu { TrackMenu(track: track) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(name)
    }
}

// MARK: Artist groups

struct GroupListView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @State private var editing: ArtistGroup?
    @State private var creating = false

    var body: some View {
        List {
            Button { creating = true } label: { Label("Nouveau groupe d'artistes", systemImage: "plus.circle.fill") }
            if library.groups.isEmpty {
                Text("Rassemblez des artistes que vous écoutez ensemble (« French touch » : Daft Punk, Air, Justice…) et lisez-les comme un seul. Astuce : touchez longuement un artiste pour l'ajouter à un groupe.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(library.groups) { group in
                NavigationLink {
                    GroupDetailView(groupID: group.id)
                } label: {
                    HStack(spacing: 12) {
                        Text(group.symbol).font(.largeTitle)
                        VStack(alignment: .leading) {
                            Text(group.name).font(.headline)
                            Text(group.artists.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text("\(library.tracks(of: group).count)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    Button { player.play(library.tracks(of: group), shuffle: true) } label: { Label("Lecture aléatoire", systemImage: "shuffle") }
                    Button { editing = group } label: { Label("Modifier", systemImage: "pencil") }
                    Button(role: .destructive) { library.deleteGroup(group.id) } label: { Label("Supprimer", systemImage: "trash") }
                }
            }
        }
        .listStyle(.plain)
        .sheet(isPresented: $creating) { GroupEditor(group: nil) }
        .sheet(item: $editing) { GroupEditor(group: $0) }
    }
}

struct GroupDetailView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation
    let groupID: UUID
    @State private var editing = false

    var body: some View {
        if let group = library.groups.first(where: { $0.id == groupID }) {
            let tracks = library.tracks(of: group)
            List {
                HStack {
                    Button { player.play(tracks) } label: { Label("Tout lire", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    Button { player.play(tracks, shuffle: true) } label: { Label("Aléatoire", systemImage: "shuffle") }.buttonStyle(.bordered)
                    Button { editing = true } label: { Label("Modifier", systemImage: "pencil") }.buttonStyle(.bordered)
                }
                .listRowSeparator(.hidden)
                Section("Artistes") {
                    ForEach(group.artists, id: \.self) { artist in
                        Button(artist) { nav.artist = artist }
                    }
                }
                Section("\(tracks.count) morceaux") {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track)
                            .contentShape(Rectangle())
                            .onTapGesture { player.play(tracks.map(\.id), at: index) }
                            .contextMenu { TrackMenu(track: track) }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("\(group.symbol) \(group.name)")
            .sheet(isPresented: $editing) { GroupEditor(group: group) }
        }
    }
}

struct GroupEditor: View {
    @EnvironmentObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let group: ArtistGroup?
    @State private var name = ""
    @State private var symbol = "🎧"
    @State private var selected: Set<String> = []
    @State private var filter = ""

    private let symbols = ["🎧", "🔥", "🌙", "☀️", "🎹", "🎸", "🥁", "🎷", "💿", "🌊", "🪩", "⚡️", "🌿", "🖤", "❤️", "🇫🇷"]

    var body: some View {
        CompatStack {
            Form {
                Section("Nom") {
                    TextField("French touch, Chill du dimanche…", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(symbols, id: \.self) { s in
                                Text(s).font(.title)
                                    .padding(6)
                                    .background(symbol == s ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .onTapGesture { symbol = s }
                            }
                        }
                    }
                }
                Section("Artistes (\(selected.count))") {
                    TextField("Filtrer", text: $filter)
                    ForEach(library.artists.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { artist in
                        Button {
                            if selected.contains(artist.name) { selected.remove(artist.name) } else { selected.insert(artist.name) }
                        } label: {
                            HStack {
                                Text(artist.name).foregroundStyle(.primary)
                                Spacer()
                                if selected.contains(artist.name) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                    }
                }
            }
            .navigationTitle(group == nil ? "Nouveau groupe" : "Modifier le groupe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        let artists = selected.sorted()
                        if var g = group {
                            g.name = name.isEmpty ? g.name : name
                            g.symbol = symbol
                            g.artists = artists
                            library.updateGroup(g)
                        } else {
                            library.createGroup(name, artists: artists, symbol: symbol)
                        }
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear {
                if let group {
                    name = group.name
                    symbol = group.symbol
                    selected = Set(group.artists)
                }
            }
        }
    }
}

// MARK: Playlists

struct PlaylistListView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation

    var body: some View {
        List {
            Section("Listes automatiques") {
                ForEach(SmartList.allCases) { list in
                    NavigationLink {
                        let tracks = library.tracks(of: list)
                        PlaylistTracksView(title: list.title, tracks: tracks, playlistID: nil)
                    } label: {
                        Label(list.title, systemImage: list.symbol)
                            .badge(library.tracks(of: list).count)
                    }
                }
            }
            Section("Mes playlists") {
                Button { nav.newPlaylistWith = [] } label: { Label("Nouvelle playlist…", systemImage: "plus.circle.fill") }
                ForEach(library.playlists) { p in
                    NavigationLink {
                        PlaylistTracksView(title: p.name, tracks: library.tracks(p.trackIDs), playlistID: p.id)
                    } label: {
                        HStack(spacing: 12) {
                            Artwork(key: library.tracks(p.trackIDs).first?.artworkKey, size: 44)
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text("\(p.trackIDs.count) morceaux").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        Button { player.play(p.trackIDs) } label: { Label("Lire", systemImage: "play") }
                        Button { player.play(p.trackIDs, shuffle: true) } label: { Label("Aléatoire", systemImage: "shuffle") }
                        Button { library.duplicate(p.id) } label: { Label("Dupliquer", systemImage: "plus.square.on.square") }
                        Button(role: .destructive) { library.deletePlaylist(p.id) } label: { Label("Supprimer", systemImage: "trash") }
                    }
                }
                .onDelete { offsets in offsets.map { library.playlists[$0].id }.forEach(library.deletePlaylist) }
            }
        }
        .listStyle(.insetGrouped)
    }
}

struct PlaylistTracksView: View {
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    let title: String
    let tracks: [Track]
    /// A user playlist (editable), or nil for a smart list.
    let playlistID: UUID?
    @State private var renaming = false
    @State private var newName = ""
    @State private var adding = false

    var body: some View {
        let current = playlistID.flatMap { id in library.playlists.first { $0.id == id } }
        let items = current.map { library.tracks($0.trackIDs) } ?? tracks
        List {
            HStack {
                Button { player.play(items) } label: { Label("Lire", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                Button { player.play(items, shuffle: true) } label: { Label("Aléatoire", systemImage: "shuffle") }.buttonStyle(.bordered)
                Text("\(items.count) morceaux · \(Format.duration(UInt32(items.reduce(0) { $0 + $1.duration })))").font(.caption).foregroundStyle(.secondary)
            }
            .listRowSeparator(.hidden)
            .disabled(items.isEmpty)
            ForEach(Array(items.enumerated()), id: \.offset) { index, track in
                TrackRow(track: track)
                    .contentShape(Rectangle())
                    .onTapGesture { player.play(items.map(\.id), at: index) }
                    .contextMenu { TrackMenu(track: track) }
            }
            .onMove(perform: playlistID.map { id in { library.move(from: $0, to: $1, in: id) } })
            .onDelete(perform: playlistID.map { id in { library.remove(at: $0, from: id) } })
        }
        .listStyle(.plain)
        .navigationTitle(current?.name ?? title)
        .toolbar {
            // The `if` stays inside the group: an optional ToolbarContent needs iOS 16.
            ToolbarItemGroup(placement: .primaryAction) {
                if let current {
                    Button { adding = true } label: { Label("Ajouter des morceaux", systemImage: "plus") }
                    Button { newName = current.name; renaming = true } label: { Label("Renommer", systemImage: "pencil") }
                    EditButton()
                }
            }
        }
        .textFieldAlert("Renommer la playlist", isPresented: $renaming, text: $newName, placeholder: "Nom", confirm: "OK") {
            if let id = playlistID { library.rename(id, to: newName) }
        }
        .sheet(isPresented: $adding) {
            if let id = playlistID { TrackPicker(playlistID: id) }
        }
    }
}

/// Picks tracks to add to a playlist.
struct TrackPicker: View {
    @EnvironmentObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let playlistID: UUID
    @State private var filter = ""
    @State private var picked: [String] = []

    var body: some View {
        CompatStack {
            List(library.search(filter).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { track in
                Button {
                    if let i = picked.firstIndex(of: track.id) { picked.remove(at: i) } else { picked.append(track.id) }
                } label: {
                    HStack {
                        TrackRow(track: track)
                        Image(systemName: picked.contains(track.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked.contains(track.id) ? Color.accentColor : .secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $filter)
            .navigationTitle("Ajouter (\(picked.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        library.add(picked, to: playlistID)
                        dismiss()
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}

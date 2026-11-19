// Slskpad: a Soulseek client for iPad (iOS 16+) and iPhone (iOS 15+).

import SwiftUI

@main
struct SlskpadApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var appLock = AppLock(enabled: AppSettings.load().appLock)
    @StateObject private var library: MusicLibrary
    @StateObject private var player: Player
    @StateObject private var nav = LibraryNavigation()

    init() {
        let library = MusicLibrary()
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: Player(library: library))
    }
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(appLock)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(nav)
                .tint(.indigo)
                .onAppear {
                    let lib = library
                    model.downloadFinished = { [weak lib] in lib?.rescanSoon() }
                }
        }
        .onChange(of: phase) { phase in
            switch phase {
            case .background:
                model.enteredBackground()
                player.saveNow()
                appLock.lock(if: model.settings.appLock)
            case .active:
                model.becameActive()
                if appLock.locked { appLock.unlock() }
            default: break
            }
        }
        .commands {
            // Magic Keyboard: ⌘1…⌘5 for the sections (hold ⌘ to see them).
            CommandMenu("Aller à") {
                ForEach(Array(AppModel.Section.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { model.section = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
            CommandGroup(after: .newItem) {
                Button("Nouvelle recherche") {
                    model.section = .search
                    model.selectedSearch = nil
                }
                .keyboardShortcut("n", modifiers: .command)
                Button("Relancer les téléchargements échoués") { model.retryFailed() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            // The player from the Magic Keyboard (the media keys work too, through the system).
            CommandMenu("Lecture") {
                Button(player.isPlaying ? "Pause" : "Lecture") { player.togglePlayPause() }
                    .keyboardShortcut("p", modifiers: .command)
                Button("Morceau suivant") { player.next() }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Morceau précédent") { player.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Avancer de 10 s") { player.seek(to: player.position + 10) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Reculer de 10 s") { player.seek(to: max(0, player.position - 10)) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Divider()
                Button(player.shuffled ? "Désactiver l'aléatoire" : "Lecture aléatoire") { player.toggleShuffle() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Changer la répétition") { player.cycleRepeat() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                Button("Ajouter aux favoris / retirer") { if let id = player.current?.id { library.toggleFavorite(id) } }
                    .keyboardShortcut("l", modifiers: .command)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var appLock: AppLock
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if model.username.isEmpty || (!model.isOnline && Keychain.password(for: model.username) == nil) {
                LoginView()
            } else {
                MainView()
            }
        }
        // iPhone: buttons and toggles one size down.
        .controlSize(sizeClass == .compact ? .small : .regular)
        // Nothing shows in the app switcher, nor before Face ID when the lock is on.
        .overlay {
            if appLock.locked || phase != .active {
                PrivacyCover(locked: appLock.locked) { appLock.unlock() }
            }
        }
        .alert("Message du serveur", isPresented: Binding(get: { model.serverMessage != nil }, set: { if !$0 { model.serverMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.serverMessage ?? "")
        }
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @EnvironmentObject var nav: LibraryNavigation
    @State private var nowPlaying = false
    @State private var playlistName = ""

    var body: some View {
        navigation
        .fullScreenCover(isPresented: $nowPlaying) {
            NowPlayingView()
        }
        .task { await simulatorScript() }
        // Going to an album or artist (from the player too) shows it in the library.
        .onChange(of: nav.album) { if $0 != nil { nowPlaying = false; model.section = .library } }
        .onChange(of: nav.artist) { if $0 != nil { nowPlaying = false; model.section = .library } }
        .textFieldAlert("Nouvelle playlist", isPresented: Binding(get: { nav.newPlaylistWith != nil }, set: { if !$0 { nav.newPlaylistWith = nil } }), text: $playlistName, placeholder: "Nom", confirm: "Créer") {
            library.createPlaylist(playlistName, with: nav.newPlaylistWith ?? [])
            playlistName = ""
        } onCancel: { playlistName = "" }
        .confirmationDialog("Supprimer « \(nav.confirmDelete?.title ?? "") » de l'iPad ?", isPresented: Binding(get: { nav.confirmDelete != nil }, set: { if !$0 { nav.confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Supprimer le fichier", role: .destructive) {
                if let t = nav.confirmDelete { library.deleteFile(t.id) }
            }
        }
        .sheet(item: Binding(get: { model.browsing.map(BrowseTarget.init) }, set: { model.browsing = $0?.user })) { target in
            CompatStack {
                BrowseView(user: target.user)
            }
        }
    }

    /// The split view on iOS 16 (a stack on iPhone); on iOS 15, a list of sections that pushes each one.
    @ViewBuilder private var navigation: some View {
        if #available(iOS 16, *) {
            NavigationSplitView {
                List(selection: $model.section) {
                    ForEach(AppModel.Section.allCases) { section in
                        NavigationLink(value: section) { sectionLabel(section) }
                    }
                    Section {
                        ConnectionStatusRow()
                    }
                }
                .navigationTitle("Slskpad")
            } detail: {
                CompatStack {
                    SectionDetail(section: model.section ?? .search)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    MiniPlayer(expanded: $nowPlaying)
                }
            }
        } else {
            NavigationView {
                List {
                    ForEach(AppModel.Section.allCases) { section in
                        NavigationLink(tag: section, selection: $model.section) {
                            SectionDetail(section: section)
                        } label: { sectionLabel(section) }
                    }
                    Section {
                        ConnectionStatusRow()
                    }
                }
                .navigationTitle("Slskpad")
            }
            .navigationViewStyle(.stack)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayer(expanded: $nowPlaying)
            }
        }
    }

    private func sectionLabel(_ section: AppModel.Section) -> some View {
        Label(section.title, systemImage: section.icon)
            .badge(badge(for: section))
    }

    private func badge(for section: AppModel.Section) -> Int {
        switch section {
        case .transfers: return model.activeDownloads
        case .messages: return model.unread.count
        default: return 0
        }
    }
}

extension MainView {
    /// For trying the player in the Simulator (see AppModel.runSimulatorScript): with
    /// SLSKPAD_TEST_PLAY=1, plays the first album once the library has one, and with
    /// SLSKPAD_TEST_NOWPLAYING=1 opens the full player. Does nothing on a normal launch.
    func simulatorScript() async {
        let env = ProcessInfo.processInfo.environment
        guard env["SLSKPAD_TEST_PLAY"] == "1" else { return }
        for _ in 0..<120 where library.albums.isEmpty {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard let album = library.albums.first else { return }
        player.play(album.trackIDs)
        if env["SLSKPAD_TEST_NOWPLAYING"] == "1" { nowPlaying = true }
    }
}

/// One section of the app, with the album and artist pages the library can open on top of it.
struct SectionDetail: View {
    @EnvironmentObject var nav: LibraryNavigation
    let section: AppModel.Section

    var body: some View {
        Group {
            switch section {
            case .search: SearchView()
            case .library: LibraryView()
            case .transfers: TransfersView()
            case .messages: MessagesView()
            case .shares: SharesView()
            case .privacy: PrivacyView()
            case .settings: SettingsView()
            }
        }
        .compatDestination(isPresented: Binding(get: { nav.album != nil }, set: { if !$0 { nav.album = nil } })) {
            if let id = nav.album { AlbumDetailView(albumID: id) }
        }
        .compatDestination(isPresented: Binding(get: { nav.artist != nil }, set: { if !$0 { nav.artist = nil } })) {
            if let name = nav.artist { ArtistDetailView(name: name) }
        }
    }
}

struct BrowseTarget: Identifiable {
    let user: String
    var id: String { user }
}

struct ConnectionStatusRow: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.username).font(.subheadline.weight(.medium))
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if case .failed = model.state {
                Button("Reconnecter") { Task { await model.reconnect() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }

    private var color: Color {
        switch model.state {
        case .online: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .gray
        }
    }

    private var text: String {
        switch model.state {
        case .online: return "En ligne"
        case .connecting: return "Connexion…"
        case let .failed(why): return why
        case .disconnected: return "Hors ligne"
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var password = ""
    @State private var remember = true
    @State private var working = false
    @FocusState private var focus: Field?
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Field { case name, password }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 72))
                        .foregroundStyle(.indigo)
                    Text("Slskpad").font(.largeTitle.bold())
                    Text("Le réseau Soulseek sur votre iPad").foregroundStyle(.secondary)
                }
                VStack(spacing: 12) {
                    TextField("Pseudo", text: $name)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Mot de passe", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(login)
                    Toggle("Se souvenir de moi", isOn: $remember)
                }
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 380)

                Button(action: login) {
                    HStack {
                        if working { ProgressView().tint(.white) }
                        Text(working ? "Connexion…" : "Se connecter")
                    }
                    .frame(maxWidth: 380)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(sizeClass == .compact ? .regular : .large)
                .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                .keyboardShortcut(.defaultAction)

                if case let .failed(why) = model.state {
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                Text("Pas encore de compte ? Choisissez un pseudo et un mot de passe : le compte est créé à la première connexion. Notez bien le mot de passe, il n'existe aucun moyen de le récupérer. Partagez des fichiers en retour : beaucoup d'utilisateurs refusent les envois à ceux qui ne partagent rien.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            .padding(sizeClass == .compact ? 20 : 40)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            name = model.username
            focus = name.isEmpty ? .name : .password
        }
    }

    private func login() {
        guard !working else { return }
        working = true
        Task {
            await model.connect(username: name, password: password, remember: remember)
            working = false
        }
    }
}

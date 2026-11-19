// Searching the network: the query bar, one tab per search, results grouped by folder.

import SwiftUI

struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if !model.searches.isEmpty { tabs }
            Divider()
            if let id = model.selectedSearch, let tab = model.searches.first(where: { $0.id == id }) {
                SearchResultsView(tab: tab)
                    .id(tab.id)
            } else {
                EmptySearchView()
            }
        }
        .navigationTitle("Recherche")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if model.selectedSearch == nil { focused = true } }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Artiste, album, titre…  (-mot pour exclure)", text: $query)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(run)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            Button(action: run) {
                if sizeClass == .compact { Image(systemName: "magnifyingglass") } else { Text("Rechercher") }
            }
                .buttonStyle(.borderedProminent)
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || !model.isOnline)
            // ⌘F: back to the search field from anywhere in the screen.
            Button("") { focused = true }
                .keyboardShortcut("f", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.searches) { tab in
                    SearchTabChip(tab: tab, selected: tab.id == model.selectedSearch) {
                        model.selectedSearch = tab.id
                    } close: {
                        model.closeSearch(tab.id)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func run() {
        model.search(query)
        query = ""
    }
}

struct SearchTabChip: View {
    @ObservedObject var tab: SearchTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(tab.user.map { "\(tab.query) · \($0)" } ?? tab.query).lineLimit(1)
            Text("\(tab.fileCount)")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.secondary.opacity(0.18), in: Capsule())
            Button(action: close) { Image(systemName: "xmark").font(.caption.bold()) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
        .overlay(Capsule().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture(perform: select)
    }
}

struct EmptySearchView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "waveform.and.magnifyingglass").font(.system(size: 54)).foregroundStyle(.secondary)
            Text(model.isOnline ? "Que cherchez-vous ?" : "Hors ligne").font(.title2.bold())
            Text("Tapez des mots de l'artiste, de l'album ou du titre. Un mot précédé de « - » exclut les résultats qui le contiennent. ⌘F pour revenir ici, ⌘N pour une nouvelle recherche.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

/// One folder of one user's answer.
struct ResultGroup: Identifiable {
    let id: String
    let user: String
    let folder: String
    let files: [SharedFileEntry]
    let slotFree: Bool
    let speed: UInt32
    let queue: UInt32

    var folderName: String {
        let name = SoulseekPath.lastComponent(folder)
        return name.isEmpty ? "(racine)" : name
    }

    var totalSize: UInt64 { files.reduce(0) { $0 + $1.size } }
}

struct ResultFilter: Equatable {
    enum Sort: String, CaseIterable, Identifiable {
        case best = "Meilleurs d'abord"
        case speed = "Vitesse"
        case files = "Nombre de fichiers"
        case name = "Nom"
        var id: String { rawValue }
    }

    var text = ""
    var losslessOnly = false
    var freeSlotOnly = false
    var minBitrate = 0
    var sort = Sort.best

    var isActive: Bool { !text.isEmpty || losslessOnly || freeSlotOnly || minBitrate > 0 }

    func keeps(_ f: SharedFileEntry) -> Bool {
        if losslessOnly && !f.isLossless { return false }
        if minBitrate > 0, !f.isLossless, (f.attributes.bitrate ?? 0) < minBitrate { return false }
        if !text.isEmpty {
            let path = f.path.lowercased()
            for word in text.lowercased().split(separator: " ") where !path.contains(word) { return false }
        }
        return true
    }
}

struct SearchResultsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SearchTab
    @State private var filter = ResultFilter()
    @State private var groups: [ResultGroup] = []
    @State private var collapsed: Set<String> = []
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 0) {
            if sizeClass == .compact { compactFilterBar } else { filterBar }
            if groups.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    if tab.responses.isEmpty && Date().timeIntervalSince(tab.started) < 20 {
                        ProgressView()
                        Text("Recherche de « \(tab.query) »…").foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                        Text(tab.responses.isEmpty ? "Aucun résultat pour l'instant" : "Aucun résultat avec ces filtres").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                list
            }
        }
        .onAppear { regroup(tab.responses) }
        // @Published sends the new value before the property changes: group that value.
        .onReceive(tab.$responses) { regroup($0) }
        .onChange(of: filter) { _ in regroup(tab.responses) }
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            HStack {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("Filtrer les résultats", text: $filter.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(8)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 280)
            Toggle("Sans perte", isOn: $filter.losslessOnly).toggleStyle(.button)
            Toggle("Créneau libre", isOn: $filter.freeSlotOnly).toggleStyle(.button)
            optionsMenu
            Spacer()
            Text("\(groups.count) dossiers · \(tab.responses.count) utilisateurs")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// iPhone: the filter field on its own line, the options under it scrolling sideways.
    private var compactFilterBar: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("Filtrer les résultats", text: $filter.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(6)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Toggle("Sans perte", isOn: $filter.losslessOnly).toggleStyle(.button)
                    Toggle("Créneau libre", isOn: $filter.freeSlotOnly).toggleStyle(.button)
                    optionsMenu
                    Text("\(groups.count) dossiers · \(tab.responses.count) utilisateurs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Débit minimum", selection: $filter.minBitrate) {
                Text("Tous").tag(0)
                Text("≥ 192 kbps").tag(192)
                Text("≥ 256 kbps").tag(256)
                Text("≥ 320 kbps").tag(320)
            }
            Picker("Trier par", selection: $filter.sort) {
                ForEach(ResultFilter.Sort.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Label(filter.minBitrate > 0 ? "≥ \(filter.minBitrate)" : "Options", systemImage: "slider.horizontal.3")
        }
    }

    private var list: some View {
        let downloading = Dictionary(model.downloads.map { ($0.username + "\u{0}" + $0.remotePath, $0.state) }, uniquingKeysWith: { a, _ in a })
        return List {
            ForEach(groups) { group in
                Section {
                    if !collapsed.contains(group.id) {
                        ForEach(group.files) { file in
                            ResultRow(file: file, state: downloading[group.user + "\u{0}" + file.path]) {
                                model.download(file, from: group.user)
                            }
                            .contextMenu { menu(for: group, file: file) }
                        }
                    }
                } header: {
                    ResultGroupHeader(group: group, collapsed: collapsed.contains(group.id)) {
                        if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                    } downloadAll: {
                        model.download(group.files, from: group.user)
                    } browse: {
                        model.browsing = group.user
                    } message: {
                        model.openChat(with: group.user)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func menu(for group: ResultGroup, file: SharedFileEntry) -> some View {
        Button { model.download(file, from: group.user) } label: { Label("Télécharger", systemImage: "arrow.down.circle") }
        Button { model.download(group.files, from: group.user) } label: { Label("Télécharger tout le dossier", systemImage: "folder.badge.plus") }
        Divider()
        Button { model.browsing = group.user } label: { Label("Parcourir les partages de \(group.user)", systemImage: "folder") }
        Button { model.openChat(with: group.user) } label: { Label("Écrire à \(group.user)", systemImage: "bubble.left") }
        Button { UIPasteboard.general.string = file.path } label: { Label("Copier le chemin", systemImage: "doc.on.doc") }
        Divider()
        UserPrivacyButtons(user: group.user)
    }

    private func regroup(_ responses: [SearchResponse]) {
        var out: [ResultGroup] = []
        for r in responses {
            if filter.freeSlotOnly && !r.slotFree { continue }
            if model.isBlocked(r.username) { continue }
            var byFolder: [String: [SharedFileEntry]] = [:]
            for f in r.files where filter.keeps(f) {
                byFolder[f.folder, default: []].append(f)
            }
            for (folder, files) in byFolder {
                out.append(ResultGroup(id: r.username + "\u{0}" + folder, user: r.username, folder: folder,
                                       files: files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                                       slotFree: r.slotFree, speed: r.averageSpeed, queue: r.queueLength))
            }
        }
        switch filter.sort {
        case .best:
            out.sort { a, b in
                if a.slotFree != b.slotFree { return a.slotFree }
                if a.queue != b.queue { return a.queue < b.queue }
                return a.speed > b.speed
            }
        case .speed: out.sort { $0.speed > $1.speed }
        case .files: out.sort { $0.files.count > $1.files.count }
        case .name: out.sort { $0.folderName.localizedStandardCompare($1.folderName) == .orderedAscending }
        }
        groups = out
    }
}

struct ResultGroupHeader: View {
    let group: ResultGroup
    let collapsed: Bool
    let toggle: () -> Void
    let downloadAll: () -> Void
    let browse: () -> Void
    let message: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let compact = sizeClass == .compact
        HStack(spacing: compact ? 8 : 10) {
            Button(action: toggle) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.caption.bold())
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.folderName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                HStack(spacing: 6) {
                    Text(group.user)
                    Text("·")
                    Text("\(group.files.count) fichiers, \(Format.bytes(group.totalSize))")
                    if group.speed > 0 {
                        Text("·")
                        Text(Format.speed(Double(group.speed)))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if group.slotFree {
                Label("Libre", systemImage: "checkmark.circle.fill")
                    .iconOnly(compact)
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                Label(compact ? "\(group.queue)" : "File : \(group.queue)", systemImage: "hourglass")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Menu {
                Button(action: browse) { Label("Parcourir les partages", systemImage: "folder") }
                Button(action: message) { Label("Envoyer un message", systemImage: "bubble.left") }
                Divider()
                UserPrivacyButtons(user: group.user)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            Button(action: downloadAll) {
                Label("Tout", systemImage: "arrow.down.circle.fill")
                    .iconOnly(compact)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
        .textCase(nil)
    }
}

struct ResultRow: View {
    let file: SharedFileEntry
    let state: TransferState?
    let download: () -> Void

    var body: some View {
        Button(action: download) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(iconColor)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).lineLimit(1).foregroundStyle(.primary)
                    HStack(spacing: 8) {
                        let quality = Format.quality(file)
                        if !quality.isEmpty {
                            Text(quality)
                                .padding(.horizontal, 5)
                                .background((file.isLossless ? Color.purple : Color.blue).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                        }
                        if let d = file.attributes.duration { Text(Format.duration(d)) }
                        if let state, state != .completed { Text(state.label).foregroundStyle(Color.accentColor) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.bytes(file.size))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 26)
    }

    private var icon: String {
        switch state {
        case .completed?: return "checkmark.circle.fill"
        case nil: return "arrow.down.circle"
        case .failed?, .denied?: return "exclamationmark.circle"
        default: return "clock"
        }
    }

    private var iconColor: Color {
        switch state {
        case .completed?: return .green
        case .failed?, .denied?: return .red
        case nil: return .accentColor
        default: return .orange
        }
    }
}

// Downloads and uploads, and browsing a user's shares.

import QuickLook
import SwiftUI

struct TransfersView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: MusicLibrary
    @EnvironmentObject var player: Player
    @State private var direction = TransferDirection.download
    @State private var preview: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let items = direction == .download ? model.downloads : model.uploads
        VStack(spacing: 0) {
            Picker("Sens", selection: $direction) {
                Text("Téléchargements (\(model.downloads.count))").tag(TransferDirection.download)
                Text("Envois (\(model.uploads.count))").tag(TransferDirection.upload)
            }
            .pickerStyle(.segmented)
            .padding()
            if items.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: direction == .download ? "arrow.down.circle" : "arrow.up.circle").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text(direction == .download ? "Aucun téléchargement" : "Aucun envoi").font(.title3.bold())
                    Text(direction == .download ? "Touchez un fichier dans les résultats de recherche pour le télécharger." : "Les fichiers que d'autres prennent dans vos partages apparaissent ici.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding()
            } else {
                List {
                    ForEach(items) { t in
                        TransferRow(transfer: t)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if t.state == .completed, let url = t.localURL { open(url) }
                            }
                            .swipeActions {
                                Button(role: .destructive) { model.remove(t.id) } label: { Label("Retirer", systemImage: "trash") }
                                if t.state.canRetry, t.direction == .download {
                                    Button { model.retry(t.id) } label: { Label("Réessayer", systemImage: "arrow.clockwise") }.tint(.blue)
                                }
                            }
                            .contextMenu { menu(for: t) }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Transferts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if direction == .download {
                    Button { model.retryFailed() } label: { Label("Relancer les échecs", systemImage: "arrow.clockwise") }
                    Button {
                        if let url = Folders.filesAppURL(for: Folders.downloads) { openURL(url) }
                    } label: { Label("Ouvrir dans Fichiers", systemImage: "folder") }
                }
                Button { model.clearFinished(direction) } label: { Label("Effacer les terminés", systemImage: "checkmark.circle.badge.xmark") }
            }
        }
        .quickLookPreview($preview)
    }

    /// A finished download: in the player when it's music of the library, else a preview.
    private func open(_ url: URL) {
        let base = Folders.documents.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        if path.hasPrefix(base), library.track(String(path.dropFirst(base.count))) != nil {
            player.play([String(path.dropFirst(base.count))])
        } else {
            preview = url
        }
    }

    @ViewBuilder
    private func menu(for t: Transfer) -> some View {
        if t.state == .completed, let url = t.localURL {
            Button { preview = url } label: { Label("Écouter / Aperçu", systemImage: "play.circle") }
            ShareButton(url: url) { Label("Partager…", systemImage: "square.and.arrow.up") }
        }
        if t.state.canRetry, t.direction == .download {
            Button { model.retry(t.id) } label: { Label("Réessayer", systemImage: "arrow.clockwise") }
        }
        if !t.state.isFinished {
            Button(role: .destructive) { model.cancel(t.id) } label: { Label("Annuler", systemImage: "xmark.circle") }
        }
        Divider()
        Button { model.browsing = t.username } label: { Label("Parcourir les partages de \(t.username)", systemImage: "folder") }
        Button { model.openChat(with: t.username) } label: { Label("Écrire à \(t.username)", systemImage: "bubble.left") }
        Button(role: .destructive) { model.remove(t.id) } label: { Label("Retirer de la liste", systemImage: "trash") }
        Divider()
        UserPrivacyButtons(user: t.username)
    }
}

struct TransferRow: View {
    let transfer: Transfer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(transfer.name).lineLimit(1)
                Text("\(transfer.folderName) · \(transfer.username)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if transfer.state == .transferring || transfer.state == .initializing || (transfer.transferred > 0 && !transfer.state.isFinished) {
                    ProgressView(value: transfer.progress)
                        .tint(color)
                }
                HStack(spacing: 8) {
                    Text(transfer.state.label).foregroundStyle(transfer.state.isFinished && transfer.state != .completed ? .red : .secondary)
                    Spacer()
                    if transfer.state == .transferring {
                        Text(Format.speed(transfer.speed))
                        if let eta = Format.timeRemaining(transfer) { Text("· \(eta)") }
                    }
                    Text(transfer.state == .completed || transfer.transferred == 0 ? Format.bytes(transfer.size) : "\(Format.bytes(transfer.transferred)) / \(Format.bytes(transfer.size))")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch transfer.state {
        case .completed: return "checkmark.circle.fill"
        case .failed, .denied: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        case .transferring: return transfer.direction == .download ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
        default: return "clock"
        }
    }

    private var color: Color {
        switch transfer.state {
        case .completed: return .green
        case .failed, .denied: return .red
        case .cancelled: return .secondary
        case .transferring: return .accentColor
        default: return .orange
        }
    }
}

struct BrowseView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let user: String
    @State private var directories: [SharedDirectory] = []
    @State private var error: String?
    @State private var loading = true
    @State private var filter = ""
    @State private var expanded: Set<String> = []

    var body: some View {
        Group {
            if loading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Récupération des partages de \(user)…").foregroundStyle(.secondary)
                }
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text(error).foregroundStyle(.secondary)
                    Button("Réessayer") { Task { await load() } }
                }
            } else {
                List {
                    ForEach(visible) { dir in
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(dir.path) || !filter.isEmpty }, set: { if $0 { expanded.insert(dir.path) } else { expanded.remove(dir.path) } })) {
                            ForEach(dir.files) { file in
                                Button {
                                    model.download(file, from: user)
                                } label: {
                                    HStack {
                                        Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor)
                                        Text(file.name).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        Text(Format.quality(file)).font(.caption).foregroundStyle(.secondary)
                                        Text(Format.bytes(file.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading) {
                                    Text(SoulseekPath.lastComponent(dir.path))
                                    Text(dir.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    model.download(dir.files, from: user)
                                } label: {
                                    Label("\(dir.files.count)", systemImage: "arrow.down.circle.fill")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .searchable(text: $filter, prompt: "Filtrer les dossiers et fichiers")
            }
        }
        .navigationTitle("Partages de \(user)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Button { model.openChat(with: user); dismiss() } label: { Label("Message", systemImage: "bubble.left") }
            }
        }
        .task { await load() }
    }

    private var visible: [SharedDirectory] {
        guard !filter.isEmpty else { return directories }
        let words = filter.lowercased().split(separator: " ")
        return directories.compactMap { dir in
            let files = dir.files.filter { f in words.allSatisfy { f.path.lowercased().contains($0) } }
            return files.isEmpty ? nil : SharedDirectory(path: dir.path, files: files)
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            directories = try await model.client.browse(user).filter { !$0.files.isEmpty }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        } catch {
            self.error = "Impossible de joindre \(user) (\(describe(error)))"
        }
        loading = false
    }
}

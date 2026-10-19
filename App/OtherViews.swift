// Private messages, shares and settings.

import SwiftUI
import UniformTypeIdentifiers

struct MessagesView: View {
    @EnvironmentObject var model: AppModel
    @State private var newChat = false
    @State private var newUser = ""

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { model.openConversation }, set: { user in
                model.openConversation = user
                if let user { model.unread.remove(user) }
            })) {
                ForEach(model.conversations.keys.sorted { lastDate($0) > lastDate($1) }, id: \.self) { user in
                    HStack {
                        Circle().fill(statusColor(user)).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user).fontWeight(model.unread.contains(user) ? .bold : .regular)
                            Text(model.conversations[user]?.last?.text ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .tag(user)
                    .contextMenu { UserPrivacyButtons(user: user) }
                    .swipeActions {
                        Button(role: .destructive) {
                            model.conversations[user] = nil
                            if model.openConversation == user { model.openConversation = nil }
                        } label: { Label("Supprimer", systemImage: "trash") }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(width: 280)
            Divider()
            if let user = model.openConversation {
                ChatView(user: user).id(user)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text("Aucune conversation ouverte").foregroundStyle(.secondary)
                    Button("Nouvelle conversation") { newChat = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Messages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { newChat = true } label: { Label("Nouvelle conversation", systemImage: "square.and.pencil") }
        }
        .alert("Écrire à…", isPresented: $newChat) {
            TextField("Pseudo", text: $newUser)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Ouvrir") {
                let user = newUser.trimmingCharacters(in: .whitespaces)
                if !user.isEmpty { model.openChat(with: user) }
                newUser = ""
            }
            Button("Annuler", role: .cancel) { newUser = "" }
        }
    }

    private func lastDate(_ user: String) -> Date {
        model.conversations[user]?.last?.date ?? .distantPast
    }

    private func statusColor(_ user: String) -> Color {
        switch model.statuses[user] {
        case .online?: return .green
        case .away?: return .orange
        default: return .gray
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    let user: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.conversations[user] ?? []) { m in
                            HStack {
                                if !m.incoming { Spacer(minLength: 60) }
                                VStack(alignment: m.incoming ? .leading : .trailing, spacing: 2) {
                                    Text(m.text)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(m.incoming ? Color(.secondarySystemBackground) : Color.accentColor, in: RoundedRectangle(cornerRadius: 16))
                                        .foregroundStyle(m.incoming ? Color.primary : Color.white)
                                    Text(m.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                                }
                                if m.incoming { Spacer(minLength: 60) }
                            }
                            .id(m.id)
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { scrollToEnd(proxy) }
                .onChange(of: model.conversations[user]?.count ?? 0) { _ in scrollToEnd(proxy) }
            }
            Divider()
            HStack(spacing: 10) {
                TextField("Message à \(user)", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(10)
        }
        .navigationTitle(user)
        .toolbar {
            Button { model.browsing = user } label: { Label("Parcourir ses partages", systemImage: "folder") }
        }
        .onAppear {
            focused = true
            model.unread.remove(user)
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        if let last = model.conversations[user]?.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    private func send() {
        model.send(text, to: user)
        text = ""
    }
}

struct SharesView: View {
    @EnvironmentObject var model: AppModel
    @State private var importing = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("Partager mes fichiers", isOn: $model.settings.shareEnabled)
                LabeledContent("Dossiers", value: "\(model.sharedFolders)")
                LabeledContent("Fichiers", value: "\(model.sharedFiles)")
                Stepper("Envois simultanés : \(model.settings.uploadSlots)", value: $model.settings.uploadSlots, in: 1...6)
            } footer: {
                Text("Les fichiers du dossier Partages (Fichiers › Sur mon iPad › Slskpad › Partages) sont visibles par les autres utilisateurs. Partager est la règle de Soulseek : beaucoup refusent d'envoyer à qui ne partage rien.")
            }
            Section("Dossier Partages") {
                Button { if let url = Folders.filesAppURL(for: Folders.shares) { openURL(url) } } label: {
                    Label("Ouvrir dans Fichiers", systemImage: "folder")
                }
                Button { importing = true } label: {
                    Label("Ajouter des fichiers…", systemImage: "plus.circle")
                }
                Button { model.rescanShares() } label: {
                    Label("Réanalyser le dossier", systemImage: "arrow.clockwise")
                }
            }
            Section {
                TextField("Nom visible", text: $model.settings.shareName)
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Nom du partage")
            } footer: {
                Text("Le nom du dossier racine tel que les autres le voient.")
            }
        }
        .navigationTitle("Partages")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.importIntoShares(urls) }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmLogout = false

    var body: some View {
        Form {
            Section("Compte") {
                LabeledContent("Pseudo", value: model.username)
                Toggle("Connexion automatique", isOn: $model.settings.autoConnect)
                Button("Se déconnecter", role: .destructive) { confirmLogout = true }
            }
            Section {
                TextField("Description", text: $model.settings.userDescription, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("Profil")
            } footer: {
                Text("Ce que voient les autres quand ils consultent vos informations.")
            }
            Section {
                Toggle("Réseau de recherche distribué", isOn: $model.settings.distributedNetwork)
                LabeledContent("Port d'écoute") {
                    TextField("2234", value: $model.settings.listenPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
                LabeledContent("Serveur") {
                    TextField("server.slsknet.org", text: $model.settings.serverHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Port du serveur") {
                    TextField("2242", value: $model.settings.serverPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
                Button("Reconnecter maintenant") { Task { await model.reconnect() } }
            } header: {
                Text("Réseau")
            } footer: {
                Text("Le réseau distribué fait arriver les recherches des autres jusqu'à vos partages. Sans redirection de port sur votre box, les autres vous joignent quand même en passant par le serveur. Les changements de serveur et de port s'appliquent à la prochaine connexion.")
            }
            Section("À propos") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                Text("Client Soulseek écrit pour iPadOS 16, d'après la documentation du protocole tenue par le projet Nicotine+. Soulseek est un réseau libre d'accès : téléchargez ce que vous avez le droit d'avoir.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Réglages")
        .confirmationDialog("Se déconnecter de \(model.username) ?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Se déconnecter", role: .destructive) { Task { await model.logOut() } }
        } message: {
            Text("Le mot de passe enregistré sera effacé de cet iPad.")
        }
    }
}

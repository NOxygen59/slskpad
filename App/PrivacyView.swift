// Privacy: the proxy, who sees our shares and profile, friends and blocked users, and what
// stays on this iPad (Face ID lock, history, backups, erasing everything).

import LocalAuthentication
import SwiftUI

struct PrivacyView: View {
    @EnvironmentObject var model: AppModel
    @State private var proxyPassword = ""
    @State private var newFriend = ""
    @State private var newBlocked = ""
    @State private var confirmErase = false
    @State private var networkChanged = false

    var body: some View {
        Form {
            Section {
                Toggle("Passer par un proxy SOCKS5", isOn: $model.settings.proxyEnabled.onChange { networkChanged = true })
                if model.settings.proxyEnabled {
                    LabeledContent("Adresse") {
                        TextField("127.0.0.1", text: $model.settings.proxyHost.onChange { networkChanged = true })
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("9050", value: $model.settings.proxyPort.onChange { networkChanged = true }, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    LabeledContent("Identifiant (facultatif)") {
                        TextField("", text: $model.settings.proxyUser.onChange { networkChanged = true })
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    if !model.settings.proxyUser.isEmpty {
                        LabeledContent("Mot de passe") {
                            SecureField("enregistré dans le trousseau", text: $proxyPassword)
                                .multilineTextAlignment(.trailing)
                                .onSubmit {
                                    model.setProxyPassword(proxyPassword)
                                    proxyPassword = ""
                                    networkChanged = true
                                }
                        }
                    }
                }
                Toggle("Accepter les connexions entrantes", isOn: $model.settings.acceptIncoming.onChange { networkChanged = true })
                    .disabled(model.settings.proxyEnabled)
                if networkChanged {
                    Button("Appliquer et reconnecter") {
                        networkChanged = false
                        Task { await model.applyNetworkPrivacy() }
                    }
                    .font(.body.bold())
                }
            } header: {
                Text("Adresse IP")
            } footer: {
                Text("Soulseek montre votre adresse IP au serveur et à chaque utilisateur avec qui vous échangez, et rien n'y est chiffré. Avec un proxy (Tor, le proxy SOCKS5 d'un fournisseur VPN…), toutes les connexions de Slskpad passent par lui, y compris la résolution des noms : le serveur et les autres voient son adresse, pas la vôtre. L'iPad n'accepte alors aucune connexion entrante ; les autres vous joignent via le serveur. Un VPN pour tout l'iPad reste le plus simple et le plus sûr.")
            }

            Section {
                Picker("Mes partages sont visibles par", selection: $model.settings.privacy.shareVisibility) {
                    Text("Tout le monde").tag(PrivacySettings.Visibility.everyone)
                    Text("Mes amis seulement").tag(PrivacySettings.Visibility.friends)
                    Text("Personne").tag(PrivacySettings.Visibility.nobody)
                }
                Toggle("Profil masqué", isOn: $model.settings.privacy.hideProfile)
                Toggle("Messages de mes amis seulement", isOn: $model.settings.privacy.messagesFromFriendsOnly)
            } header: {
                Text("Ce que les autres voient")
            } footer: {
                Text("Pour qui n'y a pas droit, vos partages paraissent vides et vos fichiers « non partagés » : rien ne dit que vous les filtrez. Le profil masqué ne montre ni description ni file d'attente.")
            }

            Section("Amis (\(model.settings.privacy.friends.count))") {
                ForEach(model.settings.privacy.friends.sorted(), id: \.self) { user in
                    Label(user, systemImage: "person.fill.checkmark")
                        .swipeActions { Button("Retirer", role: .destructive) { model.toggleFriend(user) } }
                }
                HStack {
                    TextField("Ajouter un pseudo", text: $newFriend)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addFriend)
                    Button("Ajouter", action: addFriend).disabled(newFriend.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section {
                ForEach(model.settings.privacy.blocked.sorted(), id: \.self) { user in
                    Label(user, systemImage: "hand.raised.slash.fill")
                        .foregroundStyle(.red)
                        .swipeActions { Button("Débloquer") { model.toggleBlocked(user) }.tint(.green) }
                }
                HStack {
                    TextField("Bloquer un pseudo", text: $newBlocked)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addBlocked)
                    Button("Bloquer", action: addBlocked).disabled(newBlocked.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Bloqués (\(model.settings.privacy.blocked.count))")
            } footer: {
                Text("Un utilisateur bloqué ne peut ni vous écrire, ni voir vos partages, ni vous télécharger quoi que ce soit, et ses résultats de recherche sont masqués.")
            }

            Section {
                Toggle("Verrouiller avec Face ID", isOn: $model.settings.appLock)
                Toggle("Garder l'historique des messages", isOn: $model.settings.saveConversations)
                Toggle("Exclure des sauvegardes iCloud", isOn: $model.settings.excludeFromBackups)
                Button("Effacer l'historique de recherche") {
                    for tab in model.searches { model.closeSearch(tab.id) }
                }
                Button("Tout effacer…", role: .destructive) { confirmErase = true }
            } header: {
                Text("Sur cet iPad")
            } footer: {
                Text("Slskpad se cache dans le sélecteur d'apps. Les mots de passe restent dans le trousseau de cet iPad uniquement, et l'historique est chiffré par iOS tant que l'iPad est verrouillé. Les recherches ne sont jamais enregistrées.")
            }
        }
        .navigationTitle("Confidentialité")
        .confirmationDialog("Tout effacer de cet iPad ?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Effacer l'historique et se déconnecter", role: .destructive) {
                Task { await model.eraseEverything(files: false) }
            }
            Button("Effacer aussi les fichiers téléchargés", role: .destructive) {
                Task { await model.eraseEverything(files: true) }
            }
        } message: {
            Text("Messages, recherches, liste des transferts, mots de passe enregistrés et téléchargements incomplets.")
        }
    }

    private func addFriend() {
        let user = newFriend.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty, !model.isFriend(user) { model.toggleFriend(user) }
        newFriend = ""
    }

    private func addBlocked() {
        let user = newBlocked.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty, !model.isBlocked(user) { model.toggleBlocked(user) }
        newBlocked = ""
    }
}

extension Binding {
    /// The same binding, calling `action` after each change.
    func onChange(_ action: @escaping () -> Void) -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { newValue in
            wrappedValue = newValue
            action()
        })
    }
}

/// Covers the app while it isn't in front (so the app switcher shows nothing) and while locked.
struct PrivacyCover: View {
    let locked: Bool
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: locked ? "lock.fill" : "waveform")
                    .font(.system(size: 54))
                    .foregroundStyle(.secondary)
                Text("Slskpad").font(.title.bold())
                if locked {
                    Button(action: unlock) {
                        Label("Déverrouiller", systemImage: "faceid")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
    }
}

/// Face ID (or the iPad's code) before showing anything.
@MainActor
final class AppLock: ObservableObject {
    @Published private(set) var locked: Bool

    init(enabled: Bool) {
        locked = enabled
    }

    func lock(if enabled: Bool) {
        if enabled { locked = true }
    }

    func unlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No Face ID nor code set on this iPad: nothing to check against.
            locked = false
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Déverrouiller Slskpad") { ok, _ in
            Task { @MainActor in
                if ok { self.locked = false }
            }
        }
    }
}

/// "Add to friends" / "Block" for a user, in context menus.
struct UserPrivacyButtons: View {
    @EnvironmentObject var model: AppModel
    let user: String

    var body: some View {
        Button { model.toggleFriend(user) } label: {
            Label(model.isFriend(user) ? "Retirer des amis" : "Ajouter aux amis", systemImage: model.isFriend(user) ? "person.badge.minus" : "person.badge.plus")
        }
        Button(role: model.isBlocked(user) ? nil : .destructive) { model.toggleBlocked(user) } label: {
            Label(model.isBlocked(user) ? "Débloquer \(user)" : "Bloquer \(user)", systemImage: "hand.raised")
        }
    }
}

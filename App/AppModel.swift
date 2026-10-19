// The app's state: the client's events turned into what the views show, settings, persistence.

import Foundation
import SwiftUI
import UIKit

struct AppSettings: Codable, Equatable {
    var serverHost = "server.slsknet.org"
    var serverPort: UInt16 = 2242
    var listenPort: UInt16 = 2234
    var uploadSlots = 2
    var shareEnabled = true
    var shareName = "Slskpad"
    var userDescription = ""
    var distributedNetwork = true
    var autoConnect = true
    // Privacy.
    var privacy = PrivacySettings()
    var proxyEnabled = false
    var proxyHost = "127.0.0.1"
    var proxyPort: UInt16 = 9050
    var proxyUser = ""
    var acceptIncoming = true
    var appLock = false
    var saveConversations = true
    var excludeFromBackups = false

    init() {}

    // Settings saved by an earlier version lack the newer keys: those keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        serverHost = try c.decodeIfPresent(String.self, forKey: .serverHost) ?? d.serverHost
        serverPort = try c.decodeIfPresent(UInt16.self, forKey: .serverPort) ?? d.serverPort
        listenPort = try c.decodeIfPresent(UInt16.self, forKey: .listenPort) ?? d.listenPort
        uploadSlots = try c.decodeIfPresent(Int.self, forKey: .uploadSlots) ?? d.uploadSlots
        shareEnabled = try c.decodeIfPresent(Bool.self, forKey: .shareEnabled) ?? d.shareEnabled
        shareName = try c.decodeIfPresent(String.self, forKey: .shareName) ?? d.shareName
        userDescription = try c.decodeIfPresent(String.self, forKey: .userDescription) ?? d.userDescription
        distributedNetwork = try c.decodeIfPresent(Bool.self, forKey: .distributedNetwork) ?? d.distributedNetwork
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? d.autoConnect
        privacy = try c.decodeIfPresent(PrivacySettings.self, forKey: .privacy) ?? d.privacy
        proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? d.proxyEnabled
        proxyHost = try c.decodeIfPresent(String.self, forKey: .proxyHost) ?? d.proxyHost
        proxyPort = try c.decodeIfPresent(UInt16.self, forKey: .proxyPort) ?? d.proxyPort
        proxyUser = try c.decodeIfPresent(String.self, forKey: .proxyUser) ?? d.proxyUser
        acceptIncoming = try c.decodeIfPresent(Bool.self, forKey: .acceptIncoming) ?? d.acceptIncoming
        appLock = try c.decodeIfPresent(Bool.self, forKey: .appLock) ?? d.appLock
        saveConversations = try c.decodeIfPresent(Bool.self, forKey: .saveConversations) ?? d.saveConversations
        excludeFromBackups = try c.decodeIfPresent(Bool.self, forKey: .excludeFromBackups) ?? d.excludeFromBackups
    }

    static let key = "settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// One search and its results. Its own object, so a busy search redraws only its own view.
@MainActor
final class SearchTab: ObservableObject, Identifiable {
    let id = UUID()
    let query: String
    /// Only this user's shares, when set.
    let user: String?
    var token: UInt32?
    let started = Date()
    @Published private(set) var responses: [SearchResponse] = []
    private var pending: [SearchResponse] = []

    /// Answers kept per search (the network can send thousands).
    static let maxResponses = 3000

    init(query: String, user: String? = nil) {
        self.query = query
        self.user = user
    }

    var fileCount: Int { responses.reduce(0) { $0 + $1.files.count } }

    func receive(_ r: SearchResponse) {
        guard responses.count + pending.count < Self.maxResponses else { return }
        pending.append(r)
    }

    /// Publishes what arrived since the last flush (a few times a second, not per answer).
    func flush() {
        guard !pending.isEmpty else { return }
        responses.append(contentsOf: pending)
        pending.removeAll()
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Section: String, Hashable, CaseIterable, Identifiable {
        case search, library, transfers, messages, shares, privacy, settings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .search: return "Recherche"
            case .library: return "Bibliothèque"
            case .transfers: return "Transferts"
            case .messages: return "Messages"
            case .shares: return "Partages"
            case .privacy: return "Confidentialité"
            case .settings: return "Réglages"
            }
        }

        var icon: String {
            switch self {
            case .search: return "magnifyingglass"
            case .library: return "music.note.list"
            case .transfers: return "arrow.up.arrow.down"
            case .messages: return "bubble.left.and.bubble.right"
            case .shares: return "folder"
            case .privacy: return "hand.raised"
            case .settings: return "gearshape"
            }
        }
    }

    @Published var section: Section? = .search
    @Published private(set) var state: ClientState = .disconnected
    @Published var username: String
    @Published var searches: [SearchTab] = []
    @Published var selectedSearch: UUID?
    @Published private(set) var transfers: [UUID: Transfer] = [:]
    @Published var conversations: [String: [PrivateMessage]] = [:]
    @Published var openConversation: String?
    @Published var unread: Set<String> = []
    @Published private(set) var statuses: [String: UserStatus] = [:]
    @Published private(set) var sharedFiles = 0
    @Published private(set) var sharedFolders = 0
    @Published var serverMessage: String?
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            Task { await applySettings(rescan: settings.shareEnabled != oldValue.shareEnabled || settings.shareName != oldValue.shareName) }
        }
    }
    /// A user whose shares to show (from search results, messages…).
    @Published var browsing: String?
    /// Called when a download completes (the music library looks for new tracks).
    var downloadFinished: (() -> Void)?

    let client: SoulseekClient
    private var flushTimer: Timer?
    private var saveTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        Folders.prepare()
        let settings = AppSettings.load()
        Folders.excludeFromBackups(settings.excludeFromBackups)
        self.settings = settings
        username = UserDefaults.standard.string(forKey: "username") ?? ""
        client = SoulseekClient(configuration: Self.configuration(settings))
        let saved = loadSaved()
        Task { await self.listen() }
        Task {
            await self.client.restore(saved)
            await self.client.rescanShares()
            if await self.runSimulatorScript() { return }
            if settings.autoConnect, !self.username.isEmpty, let password = Keychain.password(for: self.username) {
                await self.connect(username: self.username, password: password, remember: true)
            }
        }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.searches.forEach { $0.flush() } }
        }
    }

    /// For trying the app in the Simulator against `swift run slskpad-testserver`: launched with
    /// SLSKPAD_TEST_SERVER=host:port (and optionally SLSKPAD_TEST_SEARCH, SLSKPAD_TEST_DOWNLOAD=1,
    /// SLSKPAD_TEST_SECTION), the app logs in there, searches and downloads by itself. Without
    /// these variables (any normal launch) it does nothing.
    private func runSimulatorScript() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SLSKPAD_TEST_SERVER"], let colon = server.lastIndex(of: ":"),
              let port = UInt16(server[server.index(after: colon)...]) else { return false }
        let host = String(server[..<colon])
        await client.updateConfiguration {
            $0.serverHost = host
            $0.serverPort = port
            $0.listenPort = 0
        }
        await connect(username: env["SLSKPAD_TEST_USER"] ?? "ipad", password: "test", remember: false)
        if let query = env["SLSKPAD_TEST_SEARCH"] {
            search(query)
            if env["SLSKPAD_TEST_DOWNLOAD"] == "1", let tab = searches.first {
                for _ in 0..<40 where tab.responses.isEmpty {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                if let r = tab.responses.first, let folder = r.files.first?.folder {
                    download(r.files.filter { $0.folder == folder }, from: r.username)
                }
            }
        }
        if let raw = env["SLSKPAD_TEST_SECTION"], let s = Section(rawValue: raw) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            section = s
        }
        return true
    }

    private static func configuration(_ s: AppSettings) -> ClientConfiguration {
        let proxy = s.proxyEnabled
            ? ProxySettings(host: s.proxyHost, port: s.proxyPort, username: s.proxyUser.isEmpty ? nil : s.proxyUser,
                            password: s.proxyUser.isEmpty ? nil : Keychain.password(for: s.proxyUser, service: Keychain.proxy))
            : nil
        return ClientConfiguration(serverHost: s.serverHost, serverPort: s.serverPort, listenPort: s.listenPort,
                                   downloadsFolder: Folders.downloads, incompleteFolder: Folders.incomplete,
                                   sharedFolder: s.shareEnabled ? Folders.shares : nil, shareName: s.shareName,
                                   uploadSlots: s.uploadSlots, userDescription: s.userDescription,
                                   joinDistributedNetwork: s.distributedNetwork, proxy: proxy,
                                   acceptIncoming: s.acceptIncoming, privacy: s.privacy)
    }

    private func applySettings(rescan: Bool) async {
        let config = Self.configuration(settings)
        await client.updateConfiguration { $0 = config }
        Folders.excludeFromBackups(settings.excludeFromBackups)
        if rescan { await client.rescanShares() }
    }

    // MARK: Privacy

    /// Changing the proxy or listening applies at the next connection: reconnect now.
    func applyNetworkPrivacy() async {
        await applySettings(rescan: false)
        if isOnline || state == .connecting { await reconnect() }
    }

    func setProxyPassword(_ password: String) {
        guard !settings.proxyUser.isEmpty else { return }
        Keychain.save(password, for: settings.proxyUser, service: Keychain.proxy)
    }

    func isFriend(_ user: String) -> Bool { settings.privacy.friends.contains(user) }
    func isBlocked(_ user: String) -> Bool { settings.privacy.blocked.contains(user) }

    func toggleFriend(_ user: String) {
        if isFriend(user) {
            settings.privacy.friends.remove(user)
        } else {
            settings.privacy.friends.insert(user)
            settings.privacy.blocked.remove(user)
        }
    }

    func toggleBlocked(_ user: String) {
        if isBlocked(user) {
            settings.privacy.blocked.remove(user)
        } else {
            settings.privacy.blocked.insert(user)
            settings.privacy.friends.remove(user)
            conversations[user] = nil
            unread.remove(user)
            if openConversation == user { openConversation = nil }
            for t in transfers.values where t.username == user && !t.state.isFinished { cancel(t.id) }
            scheduleSave()
        }
    }

    /// Erases every trace on this iPad: conversations, searches, the transfer list, saved
    /// passwords; with `files`, the downloads too. Then logs out.
    func eraseEverything(files: Bool) async {
        await client.disconnect()
        for t in transfers.values { await client.remove(t.id) }
        transfers = [:]
        conversations = [:]
        unread = []
        openConversation = nil
        searches = []
        selectedSearch = nil
        Keychain.delete(for: username)
        if !settings.proxyUser.isEmpty { Keychain.delete(for: settings.proxyUser, service: Keychain.proxy) }
        let fm = FileManager.default
        try? fm.removeItem(at: Self.savedURL)
        try? fm.removeItem(at: Folders.incomplete)
        if files { try? fm.removeItem(at: Folders.downloads) }
        Folders.prepare()
        UserDefaults.standard.removeObject(forKey: "username")
        username = ""
        state = .disconnected
    }

    var isOnline: Bool {
        if case .online = state { return true }
        return false
    }

    // MARK: Events

    private func listen() async {
        for await event in client.events {
            handle(event)
        }
    }

    private func handle(_ event: ClientEvent) {
        switch event {
        case let .state(s):
            state = s
        case let .searchResponse(r):
            searches.first { $0.token == r.token }?.receive(r)
        case let .transfer(t):
            if t.direction == .download, t.state == .completed, transfers[t.id]?.state != .completed { downloadFinished?() }
            transfers[t.id] = t
            scheduleSave()
        case let .transferRemoved(id):
            transfers[id] = nil
            scheduleSave()
        case let .privateMessage(m):
            conversations[m.username, default: []].append(m)
            if openConversation != m.username || section != .messages { unread.insert(m.username) }
            scheduleSave()
        case let .userStatus(user, status):
            statuses[user] = status
        case let .adminMessage(text):
            serverMessage = text
        case let .shares(dirs, files):
            sharedFolders = dirs
            sharedFiles = files
        }
    }

    // MARK: Account

    func connect(username: String, password: String, remember: Bool) async {
        let name = username.trimmingCharacters(in: .whitespaces)
        self.username = name
        UserDefaults.standard.set(name, forKey: "username")
        do {
            try await client.connect(username: name, password: password)
            if remember { Keychain.save(password, for: name) }
        } catch {
            state = .failed(describe(error))
        }
    }

    func reconnect() async {
        guard !username.isEmpty, let password = Keychain.password(for: username) else { return }
        await connect(username: username, password: password, remember: true)
    }

    func logOut() async {
        await client.disconnect()
        Keychain.delete(for: username)
        state = .disconnected
    }

    // MARK: Searches

    func search(_ query: String, user: String? = nil) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let tab = SearchTab(query: q, user: user)
        searches.insert(tab, at: 0)
        selectedSearch = tab.id
        section = .search
        Task {
            do {
                if let user {
                    tab.token = try await client.search(q, user: user)
                } else {
                    tab.token = try await client.search(q)
                }
            } catch {
                state = .failed(describe(error))
            }
        }
    }

    func closeSearch(_ id: UUID) {
        guard let i = searches.firstIndex(where: { $0.id == id }) else { return }
        let tab = searches.remove(at: i)
        if let token = tab.token { Task { await client.stopSearch(token) } }
        if selectedSearch == id { selectedSearch = searches.first?.id }
    }

    // MARK: Transfers

    func download(_ file: SharedFileEntry, from user: String) {
        Task { await client.download(file, from: user) }
    }

    func download(_ files: [SharedFileEntry], from user: String) {
        Task {
            for f in files { await client.download(f, from: user) }
        }
    }

    func retry(_ id: UUID) { Task { await client.retry(id) } }
    func cancel(_ id: UUID) { Task { await client.cancel(id) } }
    func remove(_ id: UUID) { Task { await client.remove(id) } }

    func clearFinished(_ direction: TransferDirection) {
        for t in transfers.values where t.direction == direction && t.state.isFinished {
            remove(t.id)
        }
    }

    func retryFailed() {
        for t in transfers.values where t.direction == .download && t.state.canRetry && t.state != .cancelled {
            retry(t.id)
        }
    }

    var downloads: [Transfer] {
        transfers.values.filter { $0.direction == .download }.sorted(by: Self.newestFirst)
    }

    var uploads: [Transfer] {
        transfers.values.filter { $0.direction == .upload }.sorted(by: Self.newestFirst)
    }

    /// Newest first; a folder queued at once keeps its files' order.
    private static func newestFirst(_ a: Transfer, _ b: Transfer) -> Bool {
        if abs(a.addedAt.timeIntervalSince(b.addedAt)) > 1 { return a.addedAt > b.addedAt }
        return a.remotePath.localizedStandardCompare(b.remotePath) == .orderedAscending
    }

    var activeDownloads: Int {
        transfers.values.filter { $0.direction == .download && !$0.state.isFinished }.count
    }

    // MARK: Messages

    func send(_ text: String, to user: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Task {
            do {
                let m = try await client.sendMessage(t, to: user)
                conversations[user, default: []].append(m)
                scheduleSave()
            } catch {
                state = .failed(describe(error))
            }
        }
    }

    func openChat(with user: String) {
        if conversations[user] == nil { conversations[user] = [] }
        openConversation = user
        unread.remove(user)
        section = .messages
        Task { await client.watch(user) }
    }

    // MARK: Shares

    func rescanShares() {
        Task { await client.rescanShares() }
    }

    /// Copies files picked in Files into the shared folder.
    func importIntoShares(_ urls: [URL]) {
        Task.detached(priority: .utility) {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let target = Folders.shares.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.copyItem(at: url, to: target)
            }
            await self.client.rescanShares()
        }
    }

    // MARK: Background

    /// iPadOS suspends apps soon after they leave the screen: ask for the usual extra time so
    /// running transfers can get further (or finish).
    func enteredBackground() {
        guard backgroundTask == .invalid, activeDownloads > 0 || transfers.values.contains(where: { $0.direction == .upload && !$0.state.isFinished }) else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "transferts") { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }
    }

    func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func becameActive() {
        endBackground()
        if case .failed = state, settings.autoConnect { Task { await reconnect() } }
    }

    // MARK: Persistence

    private struct Saved: Codable {
        var transfers: [Transfer]
        var conversations: [String: [PrivateMessage]]
    }

    private static var savedURL: URL { Folders.support.appendingPathComponent("etat.json") }

    /// The conversations and transfers of the last session (transfers go to the client).
    private func loadSaved() -> [Transfer] {
        guard let data = try? Data(contentsOf: Self.savedURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
        conversations = saved.conversations
        for t in saved.transfers { transfers[t.id] = t }
        return saved.transfers
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            let saved = Saved(transfers: Array(transfers.values), conversations: settings.saveConversations ? conversations : [:])
            if let data = try? JSONEncoder().encode(saved) {
                // Encrypted by iOS while the iPad is locked (readable again once unlocked).
                try? data.write(to: Self.savedURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
        }
    }
}

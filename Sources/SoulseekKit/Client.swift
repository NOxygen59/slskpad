// The Soulseek client: the server connection, peer connections (direct and through the server),
// searches, downloads, uploads of our shares, private messages and the distributed search network.
//
// Everything runs in one actor; each connection has a read loop that hands its messages to it.

import Foundation
import Network

/// Who sees what of us.
public struct PrivacySettings: Sendable, Equatable, Codable {
    public enum Visibility: String, Sendable, Codable, CaseIterable {
        /// Everyone may search, browse and download our shares.
        case everyone
        /// Only our friends; to everyone else we share nothing.
        case friends
        /// No one.
        case nobody
    }

    public var shareVisibility: Visibility = .everyone
    public var friends: Set<String> = []
    /// Users we have nothing to do with: no messages, searches, browsing, downloads or connections.
    public var blocked: Set<String> = []
    /// An empty profile (no description) for everyone.
    public var hideProfile = false
    /// Private messages from anyone but our friends are dropped.
    public var messagesFromFriendsOnly = false

    public init() {}

    public func isBlocked(_ user: String) -> Bool { blocked.contains(user) }

    public func mayAccessShares(_ user: String) -> Bool {
        guard !isBlocked(user) else { return false }
        switch shareVisibility {
        case .everyone: return true
        case .friends: return friends.contains(user)
        case .nobody: return false
        }
    }

    public func acceptsMessage(from user: String) -> Bool {
        !isBlocked(user) && (!messagesFromFriendsOnly || friends.contains(user))
    }
}

public struct ClientConfiguration: Sendable {
    public var serverHost: String
    public var serverPort: UInt16
    /// The port peers connect to (0: any free port). Behind a router without port forwarding,
    /// peers still reach us through the server (indirect connections).
    public var listenPort: UInt16
    public var downloadsFolder: URL
    public var incompleteFolder: URL
    public var sharedFolder: URL?
    /// The name peers see as the root of our shares.
    public var shareName: String
    public var uploadSlots: Int
    public var userDescription: String
    /// Join the distributed network, which brings other users' searches to our shares.
    public var joinDistributedNetwork: Bool
    /// Every connection (server and peers) goes through this SOCKS5 proxy: the server and peers
    /// see its address, not ours. We then accept no incoming connections.
    public var proxy: ProxySettings?
    /// Listen for peers' direct connections. Off, peers reach us only through the server, and we
    /// always connect out ourselves.
    public var acceptIncoming: Bool
    public var privacy: PrivacySettings

    /// Listening is off behind a proxy: an incoming connection would need our real address.
    var listens: Bool { acceptIncoming && proxy == nil }

    public init(serverHost: String = "server.slsknet.org", serverPort: UInt16 = 2242, listenPort: UInt16 = 2234,
                downloadsFolder: URL, incompleteFolder: URL, sharedFolder: URL? = nil, shareName: String = "Slskpad",
                uploadSlots: Int = 2, userDescription: String = "", joinDistributedNetwork: Bool = true,
                proxy: ProxySettings? = nil, acceptIncoming: Bool = true, privacy: PrivacySettings = PrivacySettings()) {
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.listenPort = listenPort
        self.downloadsFolder = downloadsFolder
        self.incompleteFolder = incompleteFolder
        self.sharedFolder = sharedFolder
        self.shareName = shareName
        self.uploadSlots = uploadSlots
        self.userDescription = userDescription
        self.joinDistributedNetwork = joinDistributedNetwork
        self.proxy = proxy
        self.acceptIncoming = acceptIncoming
        self.privacy = privacy
    }
}

public enum ClientState: Equatable, Sendable {
    case disconnected
    case connecting
    case online(greeting: String)
    case failed(String)
}

public enum ClientEvent: Sendable {
    case state(ClientState)
    case searchResponse(SearchResponse)
    case transfer(Transfer)
    case transferRemoved(UUID)
    case privateMessage(PrivateMessage)
    case userStatus(username: String, status: UserStatus)
    case adminMessage(String)
    case shares(directories: Int, files: Int)
}

/// A message for the user about `error`.
public func describe(_ error: Error) -> String {
    switch error {
    case let e as ClientError: return e.description
    case let e as ConnectionError: return e.description
    case let e as WireError: return e.description
    default: return error.localizedDescription
    }
}

public enum ClientError: Error, Equatable, CustomStringConvertible {
    case notConnected
    case loginRejected(reason: String, detail: String?)
    case unexpectedReply

    public var description: String {
        switch self {
        case .notConnected: return "Pas connecté au serveur"
        case let .loginRejected(reason, detail):
            switch reason {
            case "INVALIDPASS": return "Mot de passe incorrect pour ce pseudo"
            case "INVALIDUSERNAME": return "Pseudo invalide" + (detail.map { " (\($0))" } ?? "")
            case "EMPTYPASSWORD": return "Le mot de passe est vide"
            case "INVALIDVERSION": return "Version du client refusée par le serveur"
            case "SVRFULL": return "Le serveur est plein, réessayez plus tard"
            case "SVRPRIVATE": return "Le serveur n'accepte pas de nouveaux comptes"
            default: return "Connexion refusée : \(reason)"
            }
        case .unexpectedReply: return "Réponse inattendue du serveur"
        }
    }
}

/// Continuations waiting for an answer, by key, each with its own id so it can time out alone.
/// Only ever used inside the actor.
final class Pending<Key: Hashable, Value>: @unchecked Sendable {
    private var waiters: [Key: [UUID: CheckedContinuation<Value, Error>]] = [:]

    func add(_ key: Key, _ id: UUID, _ c: CheckedContinuation<Value, Error>) {
        waiters[key, default: [:]][id] = c
    }

    func has(_ key: Key) -> Bool { waiters[key]?.isEmpty == false }

    @discardableResult
    func resolve(_ key: Key, _ value: Value) -> Bool {
        guard let all = waiters.removeValue(forKey: key) else { return false }
        all.values.forEach { $0.resume(returning: value) }
        return !all.isEmpty
    }

    func fail(_ key: Key, _ error: Error) {
        waiters.removeValue(forKey: key)?.values.forEach { $0.resume(throwing: error) }
    }

    func expire(_ key: Key, _ id: UUID, _ error: Error) {
        guard let c = waiters[key]?.removeValue(forKey: id) else { return }
        if waiters[key]?.isEmpty == true { waiters[key] = nil }
        c.resume(throwing: error)
    }

    func failAll(_ error: Error) {
        let all = waiters
        waiters = [:]
        all.values.forEach { $0.values.forEach { $0.resume(throwing: error) } }
    }
}

public actor SoulseekClient {
    public nonisolated let events: AsyncStream<ClientEvent>
    private let emitter: AsyncStream<ClientEvent>.Continuation

    private var config: ClientConfiguration
    private var server: Connection?
    private var listener: Listener?
    public private(set) var username = ""
    public private(set) var state: ClientState = .disconnected
    public private(set) var listenPort: UInt16 = 0
    private var nextTokenValue = UInt32.random(in: 100_000...2_000_000_000)
    private var pingTask: Task<Void, Never>?

    // Peers.
    private var peers: [String: Connection] = [:]
    private var peersOpening: [String: Task<Connection, Error>] = [:]
    private let addresses = Pending<String, (String, UInt16)>()
    private let indirect = Pending<UInt32, Connection>()

    // Searches, browsing, user info.
    private var searches: Set<UInt32> = []
    private let browses = Pending<String, [SharedDirectory]>()
    private let folders = Pending<UInt32, [SharedDirectory]>()
    private let infos = Pending<String, UserInfo>()

    // Transfers.
    private var transfers: [UUID: Transfer] = [:]
    private var downloadTokens: [UInt32: UUID] = [:]
    private let uploadAnswers = Pending<UInt32, (Bool, String?)>()
    private var uploadQueue: [UUID] = []
    private var activeUploads: Set<UUID> = []
    private var lastProgress: [UUID: Date] = [:]
    private var averageUploadSpeed: UInt32 = 0

    // Shares.
    private var shares = ShareIndex()
    private var excludedPhrases: [String] = []

    // Distributed network.
    private var parent: Connection?
    private var parentCandidates: [ObjectIdentifier: Connection] = [:]

    public init(configuration: ClientConfiguration) {
        config = configuration
        (events, emitter) = AsyncStream.makeStream(of: ClientEvent.self, bufferingPolicy: .bufferingNewest(10_000))
    }

    private func emit(_ e: ClientEvent) { emitter.yield(e) }

    private func setState(_ s: ClientState) {
        state = s
        emit(.state(s))
    }

    private func nextToken() -> UInt32 {
        nextTokenValue = nextTokenValue &+ 1
        if nextTokenValue == 0 { nextTokenValue = 1 }
        return nextTokenValue
    }

    public func updateConfiguration(_ change: (inout ClientConfiguration) -> Void) {
        let before = config.privacy.shareVisibility
        change(&config)
        if config.privacy.shareVisibility != before { announceShares() }
    }

    /// Our share counts, as the server shows them to everyone: none unless we share with everyone
    /// (a count would give away that we filter).
    private func announceShares() {
        let visible = config.privacy.shareVisibility == .everyone
        serverPost(.sharedFoldersFiles(dirs: visible ? UInt32(shares.directoryCount) : 0, files: visible ? UInt32(shares.fileCount) : 0))
    }

    // MARK: Server

    /// Connects and logs in. Soulseek creates the account the first time a name logs in, so the
    /// password chosen then must be kept.
    public func connect(username: String, password: String) async throws {
        disconnect()
        setState(.connecting)
        do {
            if config.listens {
                let listener = try await Listener.start(port: config.listenPort) { [weak self] nw in
                    Task { await self?.accept(nw) }
                }
                self.listener = listener
                listenPort = listener.port
            } else {
                listenPort = 0
            }
            let host = config.serverHost, port = config.serverPort, proxy = config.proxy
            let conn = try await Connection.connect(host: host, port: port, timeout: 15, keepAlive: true, proxy: proxy)
            try await conn.send(ServerRequest.login(username: username, password: password).encoded())
            let first = try await withTimeout(20) { try await conn.readFrame() }
            switch try ServerEvent.decode(first) {
            case let .loginSucceeded(greeting, _, _):
                server = conn
                self.username = username
                // Without a listening port we announce none: peers then come through the server.
                if listenPort != 0 { serverPost(.setWaitPort(UInt32(listenPort))) }
                serverPost(.setStatus(.online))
                announceShares()
                if config.joinDistributedNetwork {
                    serverPost(.haveNoParent(true))
                    // A phone is a poor relay: we take searches, but pass none on.
                    serverPost(.acceptChildren(false))
                }
                Task { await self.serverLoop(conn) }
                pingTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                        await self?.serverPostRaw(MessageWriter.frame(code: 32))
                    }
                }
                setState(.online(greeting: greeting))
                resumeUnfinishedDownloads()
            case let .loginFailed(reason, detail):
                conn.close()
                throw ClientError.loginRejected(reason: reason, detail: detail)
            default:
                conn.close()
                throw ClientError.unexpectedReply
            }
        } catch {
            listener?.stop()
            listener = nil
            setState(.failed(describe(error)))
            throw error
        }
    }

    public func disconnect() {
        pingTask?.cancel()
        pingTask = nil
        server?.close()
        server = nil
        listener?.stop()
        listener = nil
        peers.values.forEach { $0.close() }
        peers = [:]
        peersOpening.values.forEach { $0.cancel() }
        peersOpening = [:]
        parent?.close()
        parent = nil
        parentCandidates.values.forEach { $0.close() }
        parentCandidates = [:]
        addresses.failAll(ClientError.notConnected)
        indirect.failAll(ClientError.notConnected)
        browses.failAll(ClientError.notConnected)
        folders.failAll(ClientError.notConnected)
        infos.failAll(ClientError.notConnected)
        uploadAnswers.failAll(ClientError.notConnected)
        searches = []
        if case .online = state { setState(.disconnected) }
    }

    private func serverPost(_ request: ServerRequest) {
        server?.post(request.encoded())
    }

    private func serverPostRaw(_ data: Data) {
        server?.post(data)
    }

    private func serverLoop(_ conn: Connection) async {
        do {
            while true {
                let frame = try await conn.readFrame()
                guard let event = try? ServerEvent.decode(frame) else { continue }
                handle(event)
            }
        } catch {}
        guard server === conn else { return }
        disconnect()
        setState(.failed("Connexion au serveur perdue"))
    }

    private func handle(_ event: ServerEvent) {
        switch event {
        case let .peerAddress(user, ip, port):
            addresses.resolve(user, (ip, UInt16(clamping: port)))
        case let .connectToPeer(user, type, ip, port, token):
            Task { await self.answerIndirect(user: user, type: type, ip: ip, port: port, token: token) }
        case let .privateMessage(id, timestamp, user, message, _):
            // Acknowledged either way (or the server sends it again), shown only if wanted.
            serverPost(.messageAcked(id))
            guard config.privacy.acceptsMessage(from: user) else { break }
            emit(.privateMessage(PrivateMessage(username: user, text: message, date: Date(timeIntervalSince1970: TimeInterval(timestamp)), incoming: true)))
        case let .searchRequest(user, token, query):
            respondToSearch(username: user, token: token, query: query)
        case let .userStatus(user, status, _):
            emit(.userStatus(username: user, status: status))
        case let .watchedUser(user, exists, status, _):
            emit(.userStatus(username: user, status: exists ? (status ?? .offline) : .offline))
        case .relogged:
            disconnect()
            setState(.failed("Ce compte s'est connecté ailleurs"))
        case let .adminMessage(text):
            emit(.adminMessage(text))
        case let .possibleParents(list):
            if config.joinDistributedNetwork, parent == nil, parentCandidates.isEmpty {
                tryParents(list)
            }
        case let .embeddedMessage(code, body):
            if let message = try? DistributedMessage.decode(code: code, body: body), case let .search(user, token, query) = message {
                respondToSearch(username: user, token: token, query: query)
            }
        case .resetDistributed:
            dropParent()
        case let .excludedSearchPhrases(phrases):
            excludedPhrases = phrases
        case let .cantConnectToPeer(token):
            indirect.fail(token, ConnectionError.refused("le pair ne peut pas se connecter"))
        default:
            break
        }
    }

    // MARK: Peer connections

    /// The peer's address from the server.
    private func peerAddress(_ user: String) async throws -> (String, UInt16) {
        try await wait(addresses, key: user, timeout: 10) {
            self.serverPost(.getPeerAddress(user))
        }
    }

    /// Waits for `pending[key]`, after running `start` (which asks for it), up to `timeout`.
    private func wait<K: Hashable & Sendable, V>(_ pending: Pending<K, V>, key: K, timeout: Double, start: () -> Void = {}) async throws -> V {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<V, Error>) in
                pending.add(key, id, c)
                start()
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await self?.expire(pending, key, id, ConnectionError.timedOut)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.expire(pending, key, id, CancellationError()) }
        }
    }

    private func expire<K: Hashable & Sendable, V>(_ pending: Pending<K, V>, _ key: K, _ id: UUID, _ error: Error) {
        pending.expire(key, id, error)
    }

    /// A new connection of `type` to `user`: directly to their address and through the server at
    /// once (the modern order), whichever works first.
    private func openConnection(to user: String, type: ConnectionType) async throws -> Connection {
        guard server != nil else { throw ClientError.notConnected }
        let token = nextToken()
        let own = username, proxy = config.proxy
        serverPost(.connectToPeer(token: token, username: user, type: type))
        let direct: @Sendable () async throws -> Connection = { [weak self] in
            guard let self else { throw ClientError.notConnected }
            let (ip, port) = try await self.peerAddress(user)
            guard ip != "0.0.0.0", port != 0 else { throw ConnectionError.refused("adresse inconnue") }
            let c = try await Connection.connect(host: ip, port: port, timeout: 8, proxy: proxy)
            do {
                try await c.send(PeerInitMessage.peerInit(username: own, type: type.rawValue, token: 0).encoded())
            } catch {
                c.close()
                throw error
            }
            return c
        }
        let viaServer: @Sendable () async throws -> Connection = { [weak self] in
            guard let self else { throw ClientError.notConnected }
            return try await self.waitIndirect(token)
        }
        return try await firstConnection([direct, viaServer])
    }

    private func waitIndirect(_ token: UInt32) async throws -> Connection {
        try await wait(indirect, key: token, timeout: 20)
    }

    /// The first of `attempts` to connect; any later winner is closed.
    private nonisolated func firstConnection(_ attempts: [@Sendable () async throws -> Connection]) async throws -> Connection {
        try await withThrowingTaskGroup(of: Connection.self) { group in
            for attempt in attempts { group.addTask { try await attempt() } }
            var winner: Connection?
            var lastError: Error = ConnectionError.timedOut
            while let result = await group.nextResult() {
                switch result {
                case let .success(c):
                    if winner == nil {
                        winner = c
                        group.cancelAll()
                    } else {
                        c.close()
                    }
                case let .failure(error):
                    if !(error is CancellationError) { lastError = error }
                }
            }
            if let winner { return winner }
            throw lastError
        }
    }

    /// Our `P` connection to `user`, opened if needed (one at a time per user).
    private func peerConnection(_ user: String) async throws -> Connection {
        if let c = peers[user], !c.closed { return c }
        if let opening = peersOpening[user] { return try await opening.value }
        let task = Task { try await self.openConnection(to: user, type: .peer) }
        peersOpening[user] = task
        do {
            let c = try await task.value
            peersOpening[user] = nil
            registerPeer(user, c)
            return c
        } catch {
            peersOpening[user] = nil
            throw error
        }
    }

    /// A `P` connection to `user`. Connecting both directly and through the server can leave two
    /// connections to the same peer: the one in use stays in use (closing it could lose a message
    /// on its way), and the other is read as well until the peer closes it.
    private func registerPeer(_ user: String, _ c: Connection) {
        if let current = peers[user], !current.closed, current !== c {
            Task { await self.peerLoop(user, c) }
            return
        }
        peers[user] = c
        Task { await self.peerLoop(user, c) }
    }

    /// A peer asked (through the server) that we connect to them.
    private func answerIndirect(user: String, type: String, ip: String, port: UInt32, token: UInt32) async {
        guard !config.privacy.isBlocked(user) else {
            serverPost(.cantConnectToPeer(token: token, username: user))
            return
        }
        do {
            let c = try await Connection.connect(host: ip, port: UInt16(clamping: port), timeout: 10, proxy: config.proxy)
            try await c.send(PeerInitMessage.pierceFirewall(token: token).encoded())
            established(c, user: user, type: type)
        } catch {
            serverPost(.cantConnectToPeer(token: token, username: user))
        }
    }

    /// A peer connected to our port.
    private func accept(_ nw: NWConnection) async {
        guard let c = try? await Connection.accepted(nw) else {
            nw.cancel()
            return
        }
        guard let frame = try? await withTimeout(20, { try await c.readFrame(max: 64 * 1024) }),
              let message = try? PeerInitMessage.decode(frame) else {
            c.close()
            return
        }
        switch message {
        case let .pierceFirewall(token):
            if !indirect.resolve(token, c) { c.close() }
        case let .peerInit(user, type, _):
            established(c, user: user, type: type)
        }
    }

    private func established(_ c: Connection, user: String, type: String) {
        if config.privacy.isBlocked(user) {
            c.close()
            return
        }
        switch type {
        case ConnectionType.peer.rawValue: registerPeer(user, c)
        case ConnectionType.file.rawValue: Task { await self.receiveFile(c, from: user) }
        // We accept no distributed children.
        default: c.close()
        }
    }

    private func peerLoop(_ user: String, _ c: Connection) async {
        do {
            while true {
                let frame = try await c.readFrame()
                guard let message = try? PeerMessage.decode(frame) else { continue }
                // The connection in use is gone: this one takes over.
                if peers[user]?.closed ?? true { peers[user] = c }
                handle(message, from: user, on: c)
            }
        } catch {}
        if peers[user] === c { peers[user] = nil }
        c.close()
        // No connection left to this peer: whatever we were waiting for from them won't come.
        if peers[user] == nil {
            browses.fail(user, ConnectionError.closed)
            infos.fail(user, ConnectionError.closed)
        }
    }

    private func handle(_ message: PeerMessage, from user: String, on c: Connection) {
        let privacy = config.privacy
        if privacy.isBlocked(user) {
            c.close()
            return
        }
        switch message {
        case let .fileSearchResponse(response):
            if searches.contains(response.token), !privacy.isBlocked(user) {
                var r = response
                // The connection says who answered; the message's own name can lie.
                r.username = user
                emit(.searchResponse(r))
            }
        case .sharedFileListRequest:
            // Someone not allowed sees an empty share, as if we shared nothing.
            c.post(PeerMessage.sharedFileListResponse(public: privacy.mayAccessShares(user) ? shares.directories : [], private: []).encoded())
        case let .sharedFileListResponse(pub, priv):
            browses.resolve(user, pub + priv)
        case let .folderContentsRequest(token, folder):
            c.post(PeerMessage.folderContentsResponse(token: token, folder: folder, directories: privacy.mayAccessShares(user) ? shares.folderContents(folder) : []).encoded())
        case let .folderContentsResponse(token, _, directories):
            folders.resolve(token, directories)
        case .userInfoRequest:
            let info = privacy.hideProfile
                ? UserInfo(description: "", picture: nil, totalUploads: 0, queueSize: 0, slotsFree: false)
                : UserInfo(description: config.userDescription, picture: nil, totalUploads: 0, queueSize: UInt32(uploadQueue.count), slotsFree: activeUploads.count < config.uploadSlots)
            c.post(PeerMessage.userInfoResponse(info).encoded())
        case let .userInfoResponse(info):
            infos.resolve(user, info)
        case let .transferRequest(direction, token, filename, size):
            if direction == 1 {
                acceptIncoming(token: token, filename: filename, size: size, from: user, on: c)
            } else {
                // A legacy download request: queue it as QueueUpload would (never let the
                // requester open the file connection from their end).
                c.post(PeerMessage.transferResponse(token: token, allowed: false, size: nil, reason: TransferRejection.queued).encoded())
                queueUpload(filename, for: user, on: c)
            }
        case let .transferResponse(token, allowed, _, reason):
            uploadAnswers.resolve(token, (allowed, reason))
        case let .queueUpload(filename):
            queueUpload(filename, for: user, on: c)
        case let .placeInQueueRequest(filename):
            if let id = uploadQueue.first(where: { transfers[$0]?.username == user && transfers[$0]?.remotePath == filename }),
               let place = uploadQueue.firstIndex(of: id) {
                c.post(PeerMessage.placeInQueueResponse(filename: filename, place: UInt32(place + 1)).encoded())
            }
        case let .placeInQueueResponse(filename, place):
            if let id = download(from: user, path: filename), case .queuedRemotely = transfers[id]?.state {
                update(id) { $0.state = .queuedRemotely(place: place) }
            }
        case let .uploadFailed(filename):
            if let id = download(from: user, path: filename), transfers[id]?.state.isFinished == false {
                update(id) { $0.state = .failed("Envoi interrompu par le pair") }
            }
        case let .uploadDenied(filename, reason):
            if let id = download(from: user, path: filename), transfers[id]?.state.isFinished == false {
                update(id) { $0.state = .denied(Self.frenchReason(reason)) }
            }
        case .unknown:
            break
        }
    }

    static func frenchReason(_ reason: String) -> String {
        switch reason {
        case TransferRejection.fileNotShared, "File not shared": return "Fichier non partagé"
        case TransferRejection.cancelled: return "Annulé par le pair"
        case "Banned": return "Banni par ce pair"
        case "Too many files": return "Trop de fichiers en file chez ce pair"
        case "Too many megabytes": return "Trop de Mo en file chez ce pair"
        case "Pending shutdown.": return "Le pair se déconnecte"
        case TransferRejection.fileReadError: return "Le pair n'a pas pu lire le fichier"
        case "": return "Refusé"
        default: return reason
        }
    }

    // MARK: Search

    @discardableResult
    public func search(_ query: String) throws -> UInt32 {
        guard server != nil else { throw ClientError.notConnected }
        let token = nextToken()
        searches.insert(token)
        serverPost(.fileSearch(token: token, query: query))
        return token
    }

    /// Searches one user's shares.
    @discardableResult
    public func search(_ query: String, user: String) throws -> UInt32 {
        guard server != nil else { throw ClientError.notConnected }
        let token = nextToken()
        searches.insert(token)
        serverPost(.userSearch(username: user, token: token, query: query))
        return token
    }

    /// Results for `token` are no longer wanted.
    public func stopSearch(_ token: UInt32) {
        searches.remove(token)
    }

    private func respondToSearch(username searcher: String, token: UInt32, query: String) {
        guard searcher != username, shares.fileCount > 0, config.privacy.mayAccessShares(searcher) else { return }
        let results = shares.search(query, excludedPhrases: excludedPhrases)
        guard !results.isEmpty else { return }
        let response = SearchResponse(username: username, token: token, files: results, slotFree: activeUploads.count < config.uploadSlots,
                                      averageSpeed: averageUploadSpeed, queueLength: UInt32(uploadQueue.count))
        Task {
            guard let c = try? await self.peerConnection(searcher) else { return }
            c.post(PeerMessage.fileSearchResponse(response).encoded())
        }
    }

    // MARK: Users

    public func browse(_ user: String) async throws -> [SharedDirectory] {
        let c = try await peerConnection(user)
        return try await wait(browses, key: user, timeout: 120) {
            c.post(PeerMessage.sharedFileListRequest.encoded())
        }
    }

    public func folderContents(_ folder: String, user: String) async throws -> [SharedDirectory] {
        let c = try await peerConnection(user)
        let token = nextToken()
        return try await wait(folders, key: token, timeout: 60) {
            c.post(PeerMessage.folderContentsRequest(token: token, folder: folder).encoded())
        }
    }

    public func userInfo(_ user: String) async throws -> UserInfo {
        let c = try await peerConnection(user)
        return try await wait(infos, key: user, timeout: 30) {
            c.post(PeerMessage.userInfoRequest.encoded())
        }
    }

    public func watch(_ user: String) {
        serverPost(.watchUser(user))
    }

    public func sendMessage(_ text: String, to user: String) throws -> PrivateMessage {
        guard server != nil else { throw ClientError.notConnected }
        serverPost(.messageUser(username: user, message: text))
        return PrivateMessage(username: user, text: text, incoming: false)
    }

    public func setAway(_ away: Bool) {
        serverPost(.setStatus(away ? .away : .online))
    }

    // MARK: Transfers

    public func allTransfers() -> [Transfer] {
        Array(transfers.values)
    }

    /// Transfers kept from an earlier session: unfinished downloads resume at the next login.
    public func restore(_ saved: [Transfer]) {
        for var t in saved where transfers[t.id] == nil {
            if t.direction == .upload && !t.state.isFinished { t.state = .failed("Interrompu") }
            if t.direction == .download && !t.state.isFinished { t.state = .waiting }
            t.speed = 0
            transfers[t.id] = t
        }
    }

    private func update(_ id: UUID, _ change: (inout Transfer) -> Void) {
        guard var t = transfers[id] else { return }
        change(&t)
        t.updatedAt = Date()
        transfers[id] = t
        emit(.transfer(t))
    }

    /// Progress at most four times a second.
    private func progress(_ id: UUID, transferred: UInt64, speed: Double) {
        guard var t = transfers[id] else { return }
        t.transferred = transferred
        t.speed = speed
        transfers[id] = t
        let now = Date()
        if let last = lastProgress[id], now.timeIntervalSince(last) < 0.25 { return }
        lastProgress[id] = now
        t.updatedAt = now
        transfers[id] = t
        emit(.transfer(t))
    }

    private func download(from user: String, path: String) -> UUID? {
        transfers.values.first { $0.direction == .download && $0.username == user && $0.remotePath == path && !$0.state.isFinished }?.id
            ?? transfers.values.first { $0.direction == .download && $0.username == user && $0.remotePath == path && $0.state != .completed }?.id
    }

    @discardableResult
    public func download(_ file: SharedFileEntry, from user: String) -> Transfer {
        if let id = download(from: user, path: file.path), let existing = transfers[id] {
            if existing.state.canRetry { retry(id) }
            return transfers[id] ?? existing
        }
        let t = Transfer(direction: .download, username: user, remotePath: file.path, size: file.size)
        transfers[t.id] = t
        emit(.transfer(t))
        Task { await self.requestDownload(t.id) }
        return t
    }

    public func retry(_ id: UUID) {
        guard let t = transfers[id], t.state.canRetry || t.state == .waiting else { return }
        if t.direction == .download {
            update(id) { $0.state = .waiting }
            Task { await self.requestDownload(id) }
        }
    }

    public func cancel(_ id: UUID) {
        guard let t = transfers[id], !t.state.isFinished else { return }
        update(id) { $0.state = .cancelled }
        if t.direction == .upload {
            uploadQueue.removeAll { $0 == id }
            peers[t.username]?.post(PeerMessage.uploadDenied(filename: t.remotePath, reason: TransferRejection.cancelled).encoded())
        }
    }

    public func remove(_ id: UUID) {
        cancel(id)
        transfers[id] = nil
        lastProgress[id] = nil
        emit(.transferRemoved(id))
    }

    private func resumeUnfinishedDownloads() {
        for t in transfers.values where t.direction == .download && t.state == .waiting {
            Task { await self.requestDownload(t.id) }
        }
    }

    private func requestDownload(_ id: UUID) async {
        guard let t = transfers[id], t.state == .waiting else { return }
        guard server != nil else { return }
        update(id) { $0.state = .connecting }
        do {
            let c = try await peerConnection(t.username)
            guard transfers[id]?.state == .connecting else { return }
            c.post(PeerMessage.queueUpload(filename: t.remotePath).encoded())
            update(id) { $0.state = .queuedRemotely(place: nil) }
            c.post(PeerMessage.placeInQueueRequest(filename: t.remotePath).encoded())
        } catch {
            if transfers[id]?.state == .connecting {
                update(id) { $0.state = .failed("Utilisateur injoignable") }
            }
        }
    }

    /// The uploader is ready to send one of our downloads.
    private func acceptIncoming(token: UInt32, filename: String, size: UInt64?, from user: String, on c: Connection) {
        guard let id = download(from: user, path: filename), transfers[id]?.state != .cancelled else {
            c.post(PeerMessage.transferResponse(token: token, allowed: false, size: nil, reason: TransferRejection.cancelled).encoded())
            return
        }
        downloadTokens[token] = id
        update(id) {
            if let size, size > 0 { $0.size = size }
            $0.state = .initializing
        }
        c.post(PeerMessage.transferResponse(token: token, allowed: true, size: nil, reason: nil).encoded())
    }

    private func partURL(for t: Transfer) -> URL {
        let key = "\(t.username)\u{0}\(t.remotePath)"
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return config.incompleteFolder.appendingPathComponent(String(format: "%016llx", hash)).appendingPathExtension("part")
    }

    func partURLForTests(_ t: Transfer) -> URL { partURL(for: t) }

    /// Where a finished download goes: Downloads/<its folder>/<its name>, never over another file.
    private func finalURL(for t: Transfer) -> URL {
        let folder = config.downloadsFolder.appendingPathComponent(SoulseekPath.safeLocalName(t.folderName.isEmpty ? t.username : t.folderName), isDirectory: true)
        let name = SoulseekPath.safeLocalName(t.name)
        var url = folder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return url
    }

    /// A file connection for one of our downloads: token, our offset, then the data.
    private func receiveFile(_ c: Connection, from user: String) async {
        defer { c.close() }
        guard let token = try? await withTimeout(30, { try await c.readUInt32() }),
              let id = downloadTokens.removeValue(forKey: token), let t = transfers[id], t.state != .cancelled else { return }
        let fm = FileManager.default
        let part = partURL(for: t)
        do {
            try fm.createDirectory(at: config.incompleteFolder, withIntermediateDirectories: true)
            var offset: UInt64 = 0
            if let attrs = try? fm.attributesOfItem(atPath: part.path), let existing = attrs[.size] as? UInt64 {
                offset = existing <= t.size ? existing : 0
            }
            if offset == 0 {
                fm.createFile(atPath: part.path, contents: nil)
            }
            var w = MessageWriter()
            w.u64(offset)
            try await c.send(w.data)
            let handle = try FileHandle(forWritingTo: part)
            defer { try? handle.close() }
            try handle.truncate(atOffset: offset)
            try handle.seekToEnd()
            update(id) {
                $0.state = .transferring
                $0.transferred = offset
            }
            var received = offset
            let start = Date()
            while received < t.size {
                if transfers[id]?.state == .cancelled { return }
                guard let chunk = try await c.receiveSome(max: 512 * 1024) else { throw ConnectionError.closed }
                if chunk.isEmpty { continue }
                let useful = chunk.prefix(Int(min(UInt64(chunk.count), t.size - received)))
                try handle.write(contentsOf: useful)
                received += UInt64(useful.count)
                let elapsed = max(Date().timeIntervalSince(start), 0.001)
                progress(id, transferred: received, speed: Double(received - offset) / elapsed)
            }
            try handle.synchronize()
            try? handle.close()
            let destination = finalURL(for: t)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: part, to: destination)
            update(id) {
                $0.transferred = t.size
                $0.speed = 0
                $0.localURL = destination
                $0.state = .completed
            }
        } catch {
            if transfers[id]?.state == .transferring || transfers[id]?.state == .initializing {
                update(id) {
                    $0.speed = 0
                    $0.state = .failed("Transfert interrompu")
                }
            }
        }
    }

    // MARK: Uploads

    private func queueUpload(_ filename: String, for user: String, on c: Connection) {
        guard config.privacy.mayAccessShares(user), let entry = shares.entry(for: filename), shares.localFile(for: filename) != nil else {
            c.post(PeerMessage.uploadDenied(filename: filename, reason: TransferRejection.fileNotShared).encoded())
            return
        }
        if transfers.values.contains(where: { $0.direction == .upload && $0.username == user && $0.remotePath == entry.path && !$0.state.isFinished }) {
            return
        }
        let t = Transfer(direction: .upload, username: user, remotePath: entry.path, size: entry.size)
        transfers[t.id] = t
        uploadQueue.append(t.id)
        emit(.transfer(t))
        scheduleUploads()
    }

    private func scheduleUploads() {
        while activeUploads.count < max(1, config.uploadSlots), !uploadQueue.isEmpty {
            let id = uploadQueue.removeFirst()
            guard transfers[id]?.state == .waiting else { continue }
            activeUploads.insert(id)
            Task { await self.runUpload(id) }
        }
    }

    private func runUpload(_ id: UUID) async {
        defer {
            activeUploads.remove(id)
            scheduleUploads()
        }
        guard let t = transfers[id], let url = shares.localFile(for: t.remotePath) else {
            update(id) { $0.state = .failed("Fichier introuvable") }
            return
        }
        var file: Connection?
        do {
            update(id) { $0.state = .connecting }
            let c = try await peerConnection(t.username)
            let token = nextToken()
            let (allowed, reason) = try await wait(uploadAnswers, key: token, timeout: 60) {
                c.post(PeerMessage.transferRequest(direction: 1, token: token, filename: t.remotePath, size: t.size).encoded())
            }
            guard allowed else {
                update(id) { $0.state = reason == TransferRejection.cancelled ? .cancelled : .denied(Self.frenchReason(reason ?? "")) }
                return
            }
            update(id) { $0.state = .initializing }
            let f = try await openConnection(to: t.username, type: .file)
            file = f
            var w = MessageWriter()
            w.u32(token)
            try await f.send(w.data)
            let offset = try await withTimeout(30) { try await f.readUInt64() }
            guard offset <= t.size else { throw ConnectionError.failed("décalage invalide") }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            update(id) {
                $0.state = .transferring
                $0.transferred = offset
            }
            var sent = offset
            let start = Date()
            while sent < t.size {
                if transfers[id]?.state == .cancelled {
                    f.close()
                    return
                }
                let chunk = try handle.read(upToCount: Int(min(256 * 1024, t.size - sent))) ?? Data()
                guard !chunk.isEmpty else { throw ConnectionError.failed("fichier raccourci") }
                try await f.send(chunk)
                sent += UInt64(chunk.count)
                let elapsed = max(Date().timeIntervalSince(start), 0.001)
                progress(id, transferred: sent, speed: Double(sent - offset) / elapsed)
            }
            // The downloader closes the connection once it has everything.
            _ = try? await withTimeout(60) {
                while try await f.receiveSome() != nil {}
            }
            f.close()
            let elapsed = max(Date().timeIntervalSince(start), 0.001)
            let speed = UInt32(clamping: Int(Double(sent - offset) / elapsed))
            averageUploadSpeed = averageUploadSpeed == 0 ? speed : (averageUploadSpeed / 2 + speed / 2)
            serverPost(.sendUploadSpeed(speed))
            update(id) {
                $0.speed = 0
                $0.state = .completed
            }
        } catch {
            file?.close()
            if transfers[id]?.state.isFinished == false {
                update(id) {
                    $0.speed = 0
                    $0.state = .failed("Envoi interrompu")
                }
                peers[t.username]?.post(PeerMessage.uploadFailed(filename: t.remotePath).encoded())
            }
        }
    }

    // MARK: Shares

    /// Indexes the shared folder (off the actor: it can take a while) and tells the server.
    public func rescanShares() async {
        let folder = config.sharedFolder, name = config.shareName
        let index = await Task.detached(priority: .utility) { () -> ShareIndex in
            guard let folder else { return ShareIndex() }
            return ShareIndex.scan(folder: folder, virtualRoot: name)
        }.value
        shares = index
        announceShares()
        emit(.shares(directories: index.directoryCount, files: index.fileCount))
    }

    // MARK: Distributed network

    private func tryParents(_ candidates: [(username: String, ip: String, port: UInt32)]) {
        let own = username
        for candidate in candidates.prefix(5) where candidate.username != own {
            Task {
                let proxy = self.config.proxy
                guard let c = try? await Connection.connect(host: candidate.ip, port: UInt16(clamping: candidate.port), timeout: 6, proxy: proxy) else { return }
                guard (try? await c.send(PeerInitMessage.peerInit(username: own, type: ConnectionType.distributed.rawValue, token: 0).encoded())) != nil else {
                    c.close()
                    return
                }
                await self.parentLoop(c, name: candidate.username)
            }
        }
    }

    /// A possible parent's messages: the first to give its branch and pass on a search becomes
    /// our parent; the others are dropped.
    private func parentLoop(_ c: Connection, name: String) async {
        guard parent == nil else {
            c.close()
            return
        }
        parentCandidates[ObjectIdentifier(c)] = c
        // A candidate that never becomes our parent is dropped after a minute, even if silent.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
            await self?.dropCandidate(c)
        }
        let deadline = Date().addingTimeInterval(60)
        var level: Int32?
        var root: String?
        do {
            while true {
                if parent !== c, parent != nil || Date() > deadline { break }
                let frame = try await c.readFrame(max: 1 << 20)
                guard let message = try? DistributedMessage.decode(frame) else { continue }
                var search: (String, UInt32, String)?
                switch message {
                case let .branchLevel(l):
                    level = l
                    if l == 0 { root = name }
                case let .branchRoot(r):
                    root = r
                case let .search(user, token, query):
                    search = (user, token, query)
                case let .embedded(code, body):
                    if let inner = try? DistributedMessage.decode(code: code, body: body), case let .search(user, token, query) = inner {
                        search = (user, token, query)
                    }
                default:
                    break
                }
                if let (user, token, query) = search {
                    if parent == nil, let level, let root { adopt(c, level: level, root: root) }
                    if parent === c { respondToSearch(username: user, token: token, query: query) }
                }
            }
        } catch {}
        parentCandidates[ObjectIdentifier(c)] = nil
        c.close()
        if parent === c { dropParent() }
    }

    private func dropCandidate(_ c: Connection) {
        guard parent !== c, parentCandidates.removeValue(forKey: ObjectIdentifier(c)) != nil else { return }
        c.close()
    }

    private func adopt(_ c: Connection, level: Int32, root: String) {
        parent = c
        for (key, other) in parentCandidates where other !== c {
            other.close()
            parentCandidates[key] = nil
        }
        serverPost(.haveNoParent(false))
        serverPost(.branchRoot(root))
        serverPost(.branchLevel(UInt32(max(0, level) + 1)))
    }

    private func dropParent() {
        parent?.close()
        parent = nil
        if server != nil, config.joinDistributedNetwork {
            serverPost(.haveNoParent(true))
        }
    }
}

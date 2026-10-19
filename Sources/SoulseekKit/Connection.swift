// TCP connections and the listening socket, on Network.framework.

import Foundation
import Network

public enum ConnectionError: Error, Equatable, CustomStringConvertible {
    case timedOut
    case closed
    case failed(String)
    case refused(String)

    public var description: String {
        switch self {
        case .timedOut: return "délai dépassé"
        case .closed: return "connexion fermée"
        case .failed(let why): return why
        case .refused(let why): return why
        }
    }
}

/// A SOCKS5 proxy every connection goes through (Tor, a VPN provider's proxy…).
public struct ProxySettings: Sendable, Equatable, Codable {
    public var host: String
    public var port: UInt16
    public var username: String?
    public var password: String?

    public init(host: String, port: UInt16, username: String? = nil, password: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }
}

/// Runs `work`, giving up after `seconds`.
func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw ConnectionError.timedOut
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw ConnectionError.timedOut }
        return first
    }
}

/// True the first time only: a continuation resumes exactly once, whichever callback comes first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// One TCP connection. A single task reads from it at a time (each connection has one read loop);
/// any task may write.
final class Connection: @unchecked Sendable {
    let nw: NWConnection
    private let queue = DispatchQueue(label: "slskpad.connection")
    private var buffer = Data()
    private let lock = NSLock()
    private var isClosed = false

    /// Peers' frames above this are refused; the server's share lists and search results are far
    /// below it.
    static let maxFrame = 128 << 20

    var remoteDescription: String { "\(nw.endpoint)" }

    init(_ nw: NWConnection) {
        self.nw = nw
    }

    static func parameters(keepAlive: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        if keepAlive {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 60
            tcp.keepaliveInterval = 30
            tcp.keepaliveCount = 4
        }
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        return params
    }

    /// Connects to `host:port`, failing after `timeout` seconds (Network.framework would
    /// otherwise wait indefinitely for a network path).
    /// Connects to `host:port`, through `proxy` when given (SOCKS5: the proxy resolves host
    /// names, so no DNS lookup leaves the device either).
    static func connect(host: String, port: UInt16, timeout: Double = 10, keepAlive: Bool = false, proxy: ProxySettings?) async throws -> Connection {
        guard let proxy else { return try await connect(host: host, port: port, timeout: timeout, keepAlive: keepAlive) }
        guard port > 0 else { throw ConnectionError.refused("port invalide") }
        let c = try await connect(host: proxy.host, port: proxy.port, timeout: timeout, keepAlive: keepAlive)
        do {
            try await withTimeout(timeout) { try await c.socks5Connect(host: host, port: port, proxy: proxy) }
        } catch {
            c.close()
            throw error
        }
        return c
    }

    /// The SOCKS5 handshake (RFC 1928, with RFC 1929 username/password) asking the proxy to
    /// connect to `host:port`.
    func socks5Connect(host: String, port: UInt16, proxy: ProxySettings) async throws {
        let auth = !(proxy.username ?? "").isEmpty
        try await send(Data(auth ? [5, 2, 0, 2] : [5, 1, 0]))
        let choice = try await readExactly(2)
        guard choice[0] == 5 else { throw ConnectionError.failed("le proxy ne parle pas SOCKS5") }
        switch choice[1] {
        case 0: break
        case 2 where auth:
            let user = Data((proxy.username ?? "").utf8.prefix(255)), pass = Data((proxy.password ?? "").utf8.prefix(255))
            try await send(Data([1, UInt8(user.count)]) + user + Data([UInt8(pass.count)]) + pass)
            let status = try await readExactly(2)
            guard status[1] == 0 else { throw ConnectionError.refused("identifiants du proxy refusés") }
        default:
            throw ConnectionError.refused(auth ? "le proxy refuse cette authentification" : "le proxy demande un identifiant")
        }
        var request = Data([5, 1, 0])
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        if octets.count == 4, host.split(separator: ".").count == 4 {
            request.append(1)
            request.append(contentsOf: octets)
        } else {
            let name = Data(host.utf8.prefix(255))
            request.append(3)
            request.append(UInt8(name.count))
            request.append(name)
        }
        request.append(contentsOf: [UInt8(port >> 8), UInt8(port & 0xff)])
        try await send(request)
        let head = try await readExactly(4)
        guard head[0] == 5 else { throw ConnectionError.failed("réponse du proxy invalide") }
        guard head[1] == 0 else {
            let reasons: [UInt8: String] = [1: "panne du proxy", 2: "connexion interdite par le proxy", 3: "réseau injoignable",
                                            4: "hôte injoignable", 5: "connexion refusée", 6: "délai dépassé (proxy)"]
            throw ConnectionError.refused(reasons[head[1]] ?? "refus du proxy (\(head[1]))")
        }
        // The address the proxy bound for us: read and ignore.
        switch head[3] {
        case 1: _ = try await readExactly(4 + 2)
        case 3: _ = try await readExactly(Int(try await readExactly(1)[0]) + 2)
        case 4: _ = try await readExactly(16 + 2)
        default: throw ConnectionError.failed("réponse du proxy invalide")
        }
    }

    static func connect(host: String, port: UInt16, timeout: Double = 10, keepAlive: Bool = false) async throws -> Connection {
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw ConnectionError.refused("port invalide")
        }
        let connection = Connection(NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters(keepAlive: keepAlive)))
        do {
            try await withTimeout(timeout) { try await connection.start() }
        } catch {
            connection.close()
            throw error
        }
        return connection
    }

    /// Starts the connection and waits until it is ready (or fails, or the task is cancelled).
    func start() async throws {
        let nw = self.nw
        try await withTaskCancellationHandler {
            try await waitUntilReady()
        } onCancel: {
            nw.cancel()
        }
    }

    private func waitUntilReady() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            let resume: @Sendable (Result<Void, Error>) -> Void = { result in
                guard once.claim() else { return }
                continuation.resume(with: result)
            }
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: resume(.success(()))
                case .failed(let error): resume(.failure(ConnectionError.failed(error.localizedDescription)))
                case .waiting(let error): resume(.failure(ConnectionError.refused(error.localizedDescription)))
                case .cancelled:
                    resume(.failure(ConnectionError.closed))
                    self?.markClosed()
                default: break
                }
            }
            nw.start(queue: queue)
        }
        // From now on only closing matters.
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.markClosed()
            default: break
            }
        }
    }

    /// An accepted incoming connection: starts it and waits until ready.
    static func accepted(_ nw: NWConnection) async throws -> Connection {
        let connection = Connection(nw)
        try await withTimeout(10) { try await connection.start() }
        return connection
    }

    private func markClosed() {
        lock.lock()
        isClosed = true
        lock.unlock()
    }

    var closed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }

    func send(_ data: Data) async throws {
        guard !closed else { throw ConnectionError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nw.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ConnectionError.failed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Queues `data` without waiting (errors surface as the connection closing).
    func post(_ data: Data) {
        guard !closed else { return }
        nw.send(content: data, completion: .contentProcessed { _ in })
    }

    /// The next bytes received (at most `max`), or nil at the end of the stream.
    func receiveSome(max: Int = 256 * 1024) async throws -> Data? {
        if !buffer.isEmpty {
            let n = min(max, buffer.count)
            let out = buffer.prefix(n)
            buffer.removeFirst(n)
            return Data(out)
        }
        return try await receiveSomeRaw(max: max)
    }

    func readExactly(_ n: Int) async throws -> Data {
        while buffer.count < n {
            guard let chunk = try await receiveSomeRaw() else { throw ConnectionError.closed }
            buffer.append(chunk)
        }
        let out = buffer.prefix(n)
        buffer.removeFirst(n)
        return Data(out)
    }

    private func receiveSomeRaw(max: Int = 256 * 1024) async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
            nw.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: ConnectionError.failed(error.localizedDescription))
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    func readUInt32() async throws -> UInt32 {
        var r = MessageReader(try await readExactly(4))
        return try r.u32()
    }

    func readUInt64() async throws -> UInt64 {
        var r = MessageReader(try await readExactly(8))
        return try r.u64()
    }

    /// The next length-prefixed frame's contents (code and body).
    func readFrame(max: Int = Connection.maxFrame) async throws -> Data {
        let length = Int(try await readUInt32())
        guard length > 0 else { throw WireError.corrupt("empty frame") }
        guard length <= max else { throw WireError.tooLarge(length) }
        return try await readExactly(length)
    }

    func close() {
        markClosed()
        nw.cancel()
    }
}

/// The socket peers connect to.
final class Listener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "slskpad.listener")

    private(set) var port: UInt16 = 0

    /// Listens on `port` (0: any free port), trying the next few ports if it is taken.
    static func start(port: UInt16, onConnection: @escaping @Sendable (NWConnection) -> Void) async throws -> Listener {
        var lastError: Error = ConnectionError.failed("aucun port libre")
        let candidates: [UInt16] = port == 0 ? [0] : (0..<10).map { port &+ $0 }
        for candidate in candidates {
            do {
                return try await Listener(port: candidate, onConnection: onConnection)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private init(port: UInt16, onConnection: @escaping @Sendable (NWConnection) -> Void) async throws {
        let params = Connection.parameters(keepAlive: true)
        listener = try NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any)
        listener.newConnectionHandler = onConnection
        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: ConnectionError.failed(error.localizedDescription)) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: ConnectionError.closed) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.port = bound
    }

    func stop() {
        listener.cancel()
    }
}

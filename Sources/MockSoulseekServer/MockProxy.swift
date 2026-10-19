// A minimal SOCKS5 proxy on localhost (no authentication, or one username/password), relaying
// bytes both ways: for testing that every connection really goes through the proxy.

import Foundation
import Network
@testable import SoulseekKit

public actor MockProxy {
    private var listener: Listener?
    public private(set) var port: UInt16 = 0
    /// "host:port" of every CONNECT the proxy made.
    public private(set) var connects: [String] = []
    private let credentials: (String, String)?

    public static func start(username: String? = nil, password: String? = nil) async throws -> MockProxy {
        let proxy = MockProxy(credentials: username.map { ($0, password ?? "") })
        try await proxy.listen()
        return proxy
    }

    private init(credentials: (String, String)?) {
        self.credentials = credentials
    }

    private func listen() async throws {
        let l = try await Listener.start(port: 0) { [weak self] nw in
            Task { await self?.serve(nw) }
        }
        listener = l
        port = l.port
    }

    public func stop() { listener?.stop() }

    private func serve(_ nw: NWConnection) async {
        guard let client = try? await Connection.accepted(nw) else { return }
        do {
            let hello = try await client.readExactly(2)
            let methods = try await client.readExactly(Int(hello[1]))
            if let (user, pass) = credentials {
                guard methods.contains(2) else { throw ConnectionError.refused("auth") }
                try await client.send(Data([5, 2]))
                let v = try await client.readExactly(2)
                let u = String(decoding: try await client.readExactly(Int(v[1])), as: UTF8.self)
                let pl = try await client.readExactly(1)
                let p = String(decoding: try await client.readExactly(Int(pl[0])), as: UTF8.self)
                guard u == user, p == pass else {
                    try await client.send(Data([1, 1]))
                    throw ConnectionError.refused("bad credentials")
                }
                try await client.send(Data([1, 0]))
            } else {
                try await client.send(Data([5, 0]))
            }
            let head = try await client.readExactly(4)
            var host = ""
            switch head[3] {
            case 1: host = try await client.readExactly(4).map(String.init).joined(separator: ".")
            case 3: host = String(decoding: try await client.readExactly(Int(try await client.readExactly(1)[0])), as: UTF8.self)
            default: throw ConnectionError.refused("atyp")
            }
            let p = try await client.readExactly(2)
            let port = UInt16(p[0]) << 8 | UInt16(p[1])
            connects.append("\(host):\(port)")
            guard let upstream = try? await Connection.connect(host: host, port: port, timeout: 5) else {
                try await client.send(Data([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]))
                throw ConnectionError.refused("upstream")
            }
            try await client.send(Data([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]))
            Task { await Self.pump(from: client, to: upstream) }
            Task { await Self.pump(from: upstream, to: client) }
        } catch {
            client.close()
        }
    }

    private static func pump(from a: Connection, to b: Connection) async {
        while let chunk = try? await a.receiveSome(), !chunk.isEmpty || !a.closed {
            if chunk.isEmpty { continue }
            guard (try? await b.send(chunk)) != nil else { break }
        }
        a.close()
        b.close()
    }
}

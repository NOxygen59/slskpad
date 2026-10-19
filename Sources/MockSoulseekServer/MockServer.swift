// A tiny stand-in for the Soulseek server on localhost: enough of it (login, peer addresses,
// indirect connections, searches, private messages) for clients to find and reach each other.

import Foundation
import Network
@testable import SoulseekKit

public actor MockServer {
    private var listener: Listener?
    public private(set) var port: UInt16 = 0
    private var connections: [String: Connection] = [:]
    private var ports: [String: UInt32] = [:]
    /// Users whose address lookups give a closed port, so peers must reach them through the
    /// server (as behind a router without port forwarding).
    public var unreachable: Set<String> = []
    private var nextMessageID: UInt32 = 1
    public private(set) var log: [String] = []

    public static func start(port: UInt16 = 0) async throws -> MockServer {
        let server = MockServer()
        try await server.listen(port: port)
        return server
    }

    private func listen(port: UInt16) async throws {
        let l = try await Listener.start(port: port) { [weak self] nw in
            Task { await self?.accept(nw) }
        }
        listener = l
        self.port = l.port
    }

    public func setUnreachable(_ users: Set<String>) { unreachable = users }

    public func stop() {
        listener?.stop()
        connections.values.forEach { $0.close() }
    }

    private func accept(_ nw: NWConnection) async {
        guard let c = try? await Connection.accepted(nw) else { return }
        var user = ""
        do {
            while true {
                var r = MessageReader(try await c.readFrame())
                let code = try r.u32()
                if user.isEmpty {
                    guard code == 1 else { break }
                    user = try r.string()
                    connections[user] = c
                    log.append("login \(user)")
                    c.post(MessageWriter.frame(code: 1) {
                        $0.bool(true)
                        $0.string("Bienvenue sur le serveur de test")
                        $0.u32(0x7f00_0001)
                        $0.string("hash")
                        $0.bool(false)
                    })
                    continue
                }
                handle(code: code, &r, from: user)
            }
        } catch {}
        if connections[user] === c { connections[user] = nil }
        c.close()
    }

    private func handle(code: UInt32, _ r: inout MessageReader, from user: String) {
        switch code {
        case 2:
            ports[user] = (try? r.u32()) ?? 0
        case 3:
            guard let target = try? r.string() else { return }
            let port: UInt32 = unreachable.contains(target) ? 1 : (ports[target] ?? 0)
            connections[user]?.post(MessageWriter.frame(code: 3) {
                $0.string(target)
                $0.u32(0x7f00_0001)
                $0.u32(port)
                $0.u32(0)
                $0.u16zero()
            })
        case 18:
            guard let token = try? r.u32(), let target = try? r.string(), let type = try? r.string() else { return }
            log.append("connect \(user) → \(target) \(type)")
            connections[target]?.post(MessageWriter.frame(code: 18) {
                $0.string(user)
                $0.string(type)
                $0.u32(0x7f00_0001)
                $0.u32(ports[user] ?? 0)
                $0.u32(token)
                $0.bool(false)
                $0.u32(0)
                $0.u32(0)
            })
        case 22:
            guard let target = try? r.string(), let text = try? r.string() else { return }
            let id = nextMessageID
            nextMessageID += 1
            connections[target]?.post(MessageWriter.frame(code: 22) {
                $0.u32(id)
                $0.u32(UInt32(Date().timeIntervalSince1970))
                $0.string(user)
                $0.string(text)
                $0.bool(true)
            })
        case 26:
            guard let token = try? r.u32(), let query = try? r.string() else { return }
            for (name, c) in connections where name != user {
                c.post(MessageWriter.frame(code: 26) {
                    $0.string(user)
                    $0.u32(token)
                    $0.string(query)
                })
            }
        case 1001:
            guard let token = try? r.u32(), let target = try? r.string() else { return }
            connections[target]?.post(MessageWriter.frame(code: 1001) { $0.u32(token) })
        default:
            break
        }
    }
}

extension MessageWriter {
    mutating func u16zero() {
        u8(0)
        u8(0)
    }
}

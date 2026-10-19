// Two real clients, alice (who shares files) and bob, on the test server over localhost TCP.

import Foundation
import MockSoulseekServer
import XCTest
@testable import SoulseekKit

struct TimedOut: Error, CustomStringConvertible {
    var events: [String]
    var description: String { "timed out; events: \(events)" }
}

/// Collects a client's events so a test can wait for one.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ClientEvent] = []
    private var task: Task<Void, Never>?

    init(_ client: SoulseekClient) {
        task = Task { [weak self] in
            for await event in client.events {
                self?.append(event)
            }
        }
    }

    deinit { task?.cancel() }

    private func append(_ e: ClientEvent) {
        lock.lock()
        events.append(e)
        lock.unlock()
    }

    var all: [ClientEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func first<T>(timeout: Double = 20, _ match: (ClientEvent) -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for e in all {
                if let found = match(e) { return found }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TimedOut(events: all.map { e -> String in
            if case let .transfer(t) = e { return "transfer \(t.direction) \(t.state)" }
            return String("\(e)".prefix(160))
        })
    }
}

final class NetworkTests: XCTestCase {
    var root: URL!
    var server: MockServer!
    var original = Data()
    var clients: [SoulseekClient] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("slskpad-tests-\(UUID().uuidString)")
        let album = root.appendingPathComponent("alice/share/Aphex Twin/Selected Ambient Works")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        // 3 MB of varied bytes: a resumed or shifted transfer can't come out equal by chance.
        original = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: ($0 &* 2654435761) >> 13) })
        try original.write(to: album.appendingPathComponent("01 Xtal.flac"))
        try Data("hello".utf8).write(to: album.appendingPathComponent("02 Tha.mp3"))
        server = try await MockServer.start()
    }

    override func tearDown() async throws {
        for c in clients { await c.disconnect() }
        clients = []
        await server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeClient(_ name: String, shares: Bool, proxy: ProxySettings? = nil, privacy: PrivacySettings = PrivacySettings()) async -> SoulseekClient {
        let base = root.appendingPathComponent(name)
        let port = await server.port
        let config = ClientConfiguration(serverHost: "127.0.0.1", serverPort: port, listenPort: 0,
                                         downloadsFolder: base.appendingPathComponent("downloads"),
                                         incompleteFolder: base.appendingPathComponent("incomplete"),
                                         sharedFolder: shares ? base.appendingPathComponent("share") : nil,
                                         shareName: "Musique", joinDistributedNetwork: false, proxy: proxy, privacy: privacy)
        let client = SoulseekClient(configuration: config)
        clients.append(client)
        return client
    }

    /// alice shares, bob searches, browses and downloads.
    private func searchAndDownload(resumeFrom prefix: Int = 0, bobProxy: ProxySettings? = nil) async throws {
        let alice = await makeClient("alice", shares: true)
        let bob = await makeClient("bob", shares: false, proxy: bobProxy)
        let aliceLog = EventLog(alice), bobLog = EventLog(bob)
        await alice.rescanShares()
        _ = try await aliceLog.first { e -> Int? in
            if case let .shares(_, files) = e { return files }
            return nil
        }
        try await alice.connect(username: "alice", password: "test")
        try await bob.connect(username: "bob", password: "test")

        let token = try await bob.search("xtal flac")
        let response = try await bobLog.first { e -> SearchResponse? in
            if case let .searchResponse(r) = e, r.token == token { return r }
            return nil
        }
        XCTAssertEqual(response.username, "alice")
        XCTAssertEqual(response.files.map(\.name), ["01 Xtal.flac"])
        XCTAssertEqual(response.files.first?.path, "Musique\\Aphex Twin\\Selected Ambient Works\\01 Xtal.flac")
        XCTAssertEqual(response.files.first?.size, UInt64(original.count))

        let dirs = try await bob.browse("alice")
        XCTAssertEqual(dirs.map(\.path), ["Musique\\Aphex Twin\\Selected Ambient Works"])
        XCTAssertEqual(Set(dirs.flatMap(\.files).map(\.name)), ["01 Xtal.flac", "02 Tha.mp3"])

        guard let file = response.files.first else { return XCTFail("no file") }
        if prefix > 0 {
            // A partial download left by an earlier session.
            let probe = Transfer(direction: .download, username: "alice", remotePath: file.path, size: file.size)
            let part = await bob.partURLForTests(probe)
            try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            try original.prefix(prefix).write(to: part)
        }
        let transfer = await bob.download(file, from: "alice")
        let done = try await bobLog.first(timeout: 30) { e -> Transfer? in
            if case let .transfer(t) = e, t.id == transfer.id, t.state.isFinished { return t }
            return nil
        }
        XCTAssertEqual(done.state, .completed)
        let local = try XCTUnwrap(done.localURL)
        XCTAssertEqual(local.lastPathComponent, "01 Xtal.flac")
        XCTAssertEqual(local.deletingLastPathComponent().lastPathComponent, "Selected Ambient Works")
        XCTAssertEqual(try Data(contentsOf: local), original)

        // alice saw her upload complete.
        let upload = try await aliceLog.first { e -> Transfer? in
            if case let .transfer(t) = e, t.direction == .upload, t.state.isFinished { return t }
            return nil
        }
        XCTAssertEqual(upload.state, .completed)
        XCTAssertEqual(upload.username, "bob")
    }

    func testSearchBrowseAndDownloadDirectly() async throws {
        try await searchAndDownload()
    }

    /// Neither peer can be reached directly: every connection goes through the server.
    func testEverythingWorksThroughTheServerAlone() async throws {
        await server.setUnreachable(["alice", "bob"])
        try await searchAndDownload()
        // Every address lookup gave a closed port: the connections above can only have been made
        // the other way round, through the server.
        let log = await server.log
        XCTAssertTrue(log.contains("connect alice → bob P"), "\(log)")
        XCTAssertTrue(log.contains("connect alice → bob F"), "\(log)")
    }

    func testResumesAPartialDownload() async throws {
        try await searchAndDownload(resumeFrom: 1_234_567)
    }

    /// bob goes through a SOCKS5 proxy (with a password): he listens on no port, reaches the
    /// server and alice through the proxy, and alice reaches him only through the server, with
    /// bob connecting out (through the proxy) each time.
    func testEverythingThroughASocksProxy() async throws {
        let proxy = try await MockProxy.start(username: "moi", password: "secret")
        let proxyPort = await proxy.port
        try await searchAndDownload(bobProxy: ProxySettings(host: "127.0.0.1", port: proxyPort, username: "moi", password: "secret"))
        let connects = await proxy.connects
        let serverPort = await server.port
        XCTAssertTrue(connects.contains("127.0.0.1:\(serverPort)"), "\(connects)")
        // The server connection, then peer connections to alice: all of bob's traffic.
        XCTAssertGreaterThanOrEqual(connects.count, 3, "\(connects)")
        let log = await server.log
        XCTAssertTrue(log.contains("connect alice → bob F"), "alice's upload came through the server: \(log)")
    }

    func testAWrongProxyPasswordFailsTheLogin() async throws {
        let proxy = try await MockProxy.start(username: "moi", password: "secret")
        let proxyPort = await proxy.port
        let bob = await makeClient("bob", shares: false, proxy: ProxySettings(host: "127.0.0.1", port: proxyPort, username: "moi", password: "faux"))
        do {
            try await bob.connect(username: "bob", password: "test")
            XCTFail("logged in through a proxy that refused us")
        } catch {
            XCTAssertEqual(describe(error), "identifiants du proxy refusés")
        }
    }

    /// alice blocks bob: his searches find nothing of hers, his messages never reach her.
    func testABlockedUserGetsNothing() async throws {
        var privacy = PrivacySettings()
        privacy.blocked = ["bob"]
        let alice = await makeClient("alice", shares: true, privacy: privacy)
        let bob = await makeClient("bob", shares: false)
        let aliceLog = EventLog(alice), bobLog = EventLog(bob)
        await alice.rescanShares()
        try await alice.connect(username: "alice", password: "test")
        try await bob.connect(username: "bob", password: "test")
        let token = try await bob.search("xtal")
        _ = try await bob.sendMessage("coucou", to: "alice")
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertFalse(bobLog.all.contains { if case let .searchResponse(r) = $0 { return r.token == token } else { return false } })
        XCTAssertFalse(aliceLog.all.contains { if case .privateMessage = $0 { return true } else { return false } })
        let shares = try? await bob.browse("alice")
        XCTAssertTrue(shares?.isEmpty ?? true)
    }

    /// alice shares with her friend carol only: bob sees an empty share and is refused.
    func testFriendsOnlyShares() async throws {
        var privacy = PrivacySettings()
        privacy.shareVisibility = .friends
        privacy.friends = ["carol"]
        let alice = await makeClient("alice", shares: true, privacy: privacy)
        let bob = await makeClient("bob", shares: false)
        let carol = await makeClient("carol", shares: false)
        let bobLog = EventLog(bob)
        await alice.rescanShares()
        try await alice.connect(username: "alice", password: "test")
        try await bob.connect(username: "bob", password: "test")
        try await carol.connect(username: "carol", password: "test")
        let bobSees = try await bob.browse("alice")
        XCTAssertTrue(bobSees.isEmpty)
        let carolSees = try await carol.browse("alice")
        XCTAssertEqual(carolSees.flatMap(\.files).count, 2)
        let path = "Musique\\Aphex Twin\\Selected Ambient Works\\01 Xtal.flac"
        let t = await bob.download(SharedFileEntry(path: path, size: UInt64(original.count)), from: "alice")
        let done = try await bobLog.first { e -> Transfer? in
            if case let .transfer(x) = e, x.id == t.id, x.state.isFinished { return x }
            return nil
        }
        XCTAssertEqual(done.state, .denied("Fichier non partagé"))
    }

    func testFilesNotSharedAreDenied() async throws {
        let alice = await makeClient("alice", shares: true)
        let bob = await makeClient("bob", shares: false)
        let bobLog = EventLog(bob)
        await alice.rescanShares()
        try await alice.connect(username: "alice", password: "test")
        try await bob.connect(username: "bob", password: "test")
        let t = await bob.download(SharedFileEntry(path: "Musique\\..\\..\\secret.txt", size: 10), from: "alice")
        let done = try await bobLog.first { e -> Transfer? in
            if case let .transfer(x) = e, x.id == t.id, x.state.isFinished { return x }
            return nil
        }
        XCTAssertEqual(done.state, .denied("Fichier non partagé"))
    }

    func testPrivateMessages() async throws {
        let alice = await makeClient("alice", shares: false)
        let bob = await makeClient("bob", shares: false)
        let aliceLog = EventLog(alice)
        try await alice.connect(username: "alice", password: "test")
        try await bob.connect(username: "bob", password: "test")
        _ = try await bob.sendMessage("salut, t'as la suite de l'album ?", to: "alice")
        let message = try await aliceLog.first { e -> PrivateMessage? in
            if case let .privateMessage(m) = e { return m }
            return nil
        }
        XCTAssertEqual(message.username, "bob")
        XCTAssertEqual(message.text, "salut, t'as la suite de l'album ?")
        XCTAssertTrue(message.incoming)
    }

    func testLoginRejectionIsReported() async throws {
        let c = await makeClient("carol", shares: false)
        await server.stop()
        do {
            try await c.connect(username: "carol", password: "x")
            XCTFail("connected to a stopped server")
        } catch {}
        let state = await c.state
        guard case .failed = state else { return XCTFail("state \(state)") }
    }
}

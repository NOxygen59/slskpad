// Server, peer init, peer and distributed messages: encoding what we send, decoding what we get.
// Codes and layouts: https://nicotine-plus.org/doc/SLSKPROTOCOL.html

import CryptoKit
import Foundation

/// The client's identity on the network: 177 is the major version set aside for experimental
/// clients, so we impersonate no established one; the minor version is ours.
public enum ClientVersion {
    public static let major: UInt32 = 177
    public static let minor: UInt32 = 1
}

// MARK: - Server

public enum ServerRequest: Equatable {
    case login(username: String, password: String)
    case setWaitPort(UInt32)
    case getPeerAddress(String)
    case watchUser(String)
    case unwatchUser(String)
    case getUserStatus(String)
    case connectToPeer(token: UInt32, username: String, type: ConnectionType)
    case messageUser(username: String, message: String)
    case messageAcked(UInt32)
    case fileSearch(token: UInt32, query: String)
    case userSearch(username: String, token: UInt32, query: String)
    case setStatus(UserStatus)
    case sharedFoldersFiles(dirs: UInt32, files: UInt32)
    case getUserStats(String)
    case haveNoParent(Bool)
    case acceptChildren(Bool)
    case branchLevel(UInt32)
    case branchRoot(String)
    case sendUploadSpeed(UInt32)
    case cantConnectToPeer(token: UInt32, username: String)

    public func encoded() -> Data {
        switch self {
        case let .login(username, password):
            let hash = Insecure.MD5.hash(data: Data((username + password).utf8)).map { String(format: "%02x", $0) }.joined()
            return MessageWriter.frame(code: 1) {
                $0.string(username)
                $0.string(password)
                $0.u32(ClientVersion.major)
                $0.string(hash)
                $0.u32(ClientVersion.minor)
            }
        case let .setWaitPort(port): return MessageWriter.frame(code: 2) { $0.u32(port) }
        case let .getPeerAddress(user): return MessageWriter.frame(code: 3) { $0.string(user) }
        case let .watchUser(user): return MessageWriter.frame(code: 5) { $0.string(user) }
        case let .unwatchUser(user): return MessageWriter.frame(code: 6) { $0.string(user) }
        case let .getUserStatus(user): return MessageWriter.frame(code: 7) { $0.string(user) }
        case let .connectToPeer(token, username, type):
            return MessageWriter.frame(code: 18) {
                $0.u32(token)
                $0.string(username)
                $0.string(type.rawValue)
            }
        case let .messageUser(username, message):
            return MessageWriter.frame(code: 22) {
                $0.string(username)
                $0.string(message)
            }
        case let .messageAcked(id): return MessageWriter.frame(code: 23) { $0.u32(id) }
        case let .fileSearch(token, query):
            return MessageWriter.frame(code: 26) {
                $0.u32(token)
                $0.string(query)
            }
        case let .userSearch(username, token, query):
            return MessageWriter.frame(code: 42) {
                $0.string(username)
                $0.u32(token)
                $0.string(query)
            }
        case let .setStatus(status): return MessageWriter.frame(code: 28) { $0.i32(Int32(status.rawValue)) }
        case let .sharedFoldersFiles(dirs, files):
            return MessageWriter.frame(code: 35) {
                $0.u32(dirs)
                $0.u32(files)
            }
        case let .getUserStats(user): return MessageWriter.frame(code: 36) { $0.string(user) }
        case let .haveNoParent(noParent): return MessageWriter.frame(code: 71) { $0.bool(noParent) }
        case let .acceptChildren(accept): return MessageWriter.frame(code: 100) { $0.bool(accept) }
        case let .branchLevel(level): return MessageWriter.frame(code: 126) { $0.u32(level) }
        case let .branchRoot(root): return MessageWriter.frame(code: 127) { $0.string(root) }
        case let .sendUploadSpeed(speed): return MessageWriter.frame(code: 121) { $0.u32(speed) }
        case let .cantConnectToPeer(token, username):
            return MessageWriter.frame(code: 1001) {
                $0.u32(token)
                $0.string(username)
            }
        }
    }
}

public enum ServerEvent: Equatable {
    case loginSucceeded(greeting: String, ownIP: String, supporter: Bool)
    case loginFailed(reason: String, detail: String?)
    case peerAddress(username: String, ip: String, port: UInt32)
    case watchedUser(username: String, exists: Bool, status: UserStatus?, stats: UserStats?)
    case userStatus(username: String, status: UserStatus, privileged: Bool)
    case connectToPeer(username: String, type: String, ip: String, port: UInt32, token: UInt32)
    case privateMessage(id: UInt32, timestamp: UInt32, username: String, message: String, isNew: Bool)
    case searchRequest(username: String, token: UInt32, query: String)
    case userStats(username: String, stats: UserStats)
    case relogged
    case adminMessage(String)
    case possibleParents([(username: String, ip: String, port: UInt32)])
    case embeddedMessage(code: UInt8, body: Data)
    case wishlistInterval(UInt32)
    case resetDistributed
    case excludedSearchPhrases([String])
    case cantConnectToPeer(token: UInt32)
    case ignored(code: UInt32)

    public static func == (lhs: ServerEvent, rhs: ServerEvent) -> Bool {
        String(describing: lhs) == String(describing: rhs)
    }

    /// Decodes a server message body (after its length), code first.
    public static func decode(_ frame: Data) throws -> ServerEvent {
        var r = MessageReader(frame)
        let code = try r.u32()
        switch code {
        case 1:
            if try r.bool() {
                let greeting = try r.string()
                let ip = ipString(try r.u32())
                _ = try? r.string()
                let supporter = (try? r.bool()) ?? false
                return .loginSucceeded(greeting: greeting, ownIP: ip, supporter: supporter)
            }
            let reason = try r.string()
            return .loginFailed(reason: reason, detail: r.atEnd ? nil : try? r.string())
        case 3:
            let user = try r.string()
            let ip = ipString(try r.u32())
            let port = try r.u32()
            return .peerAddress(username: user, ip: ip, port: port)
        case 5:
            let user = try r.string()
            let exists = try r.bool()
            guard exists else { return .watchedUser(username: user, exists: false, status: nil, stats: nil) }
            let status = UserStatus(rawValue: try r.u32()) ?? .offline
            let speed = try r.u32(), uploads = try r.u32()
            _ = try r.u32()
            let files = try r.u32(), dirs = try r.u32()
            return .watchedUser(username: user, exists: true, status: status, stats: UserStats(averageSpeed: speed, uploads: uploads, files: files, dirs: dirs))
        case 7:
            let user = try r.string()
            let status = UserStatus(rawValue: try r.u32()) ?? .offline
            let privileged = (try? r.bool()) ?? false
            return .userStatus(username: user, status: status, privileged: privileged)
        case 18:
            let user = try r.string()
            let type = try r.string()
            let ip = ipString(try r.u32())
            let port = try r.u32()
            let token = try r.u32()
            return .connectToPeer(username: user, type: type, ip: ip, port: port, token: token)
        case 22:
            let id = try r.u32(), timestamp = try r.u32()
            let user = try r.string(), message = try r.string()
            let isNew = (try? r.bool()) ?? true
            return .privateMessage(id: id, timestamp: timestamp, username: user, message: message, isNew: isNew)
        case 26:
            let user = try r.string()
            let token = try r.u32()
            let query = try r.string()
            return .searchRequest(username: user, token: token, query: query)
        case 36:
            let user = try r.string()
            let speed = try r.u32(), uploads = try r.u32()
            _ = try r.u32()
            let files = try r.u32(), dirs = try r.u32()
            return .userStats(username: user, stats: UserStats(averageSpeed: speed, uploads: uploads, files: files, dirs: dirs))
        case 41: return .relogged
        case 66: return .adminMessage(try r.string())
        case 93:
            let distributedCode = try r.u8()
            return .embeddedMessage(code: distributedCode, body: r.rest())
        case 102:
            let n = min(Int(try r.u32()), 100)
            var parents: [(String, String, UInt32)] = []
            for _ in 0..<n {
                let user = try r.string()
                let ip = ipString(try r.u32())
                let port = try r.u32()
                parents.append((user, ip, port))
            }
            return .possibleParents(parents.map { (username: $0.0, ip: $0.1, port: $0.2) })
        case 104: return .wishlistInterval(try r.u32())
        case 130: return .resetDistributed
        case 160:
            let n = min(Int(try r.u32()), 10_000)
            var phrases: [String] = []
            for _ in 0..<n { phrases.append(try r.string()) }
            return .excludedSearchPhrases(phrases)
        case 1001: return .cantConnectToPeer(token: try r.u32())
        default: return .ignored(code: code)
        }
    }
}

// MARK: - Peer init

public enum PeerInitMessage: Equatable {
    case pierceFirewall(token: UInt32)
    case peerInit(username: String, type: String, token: UInt32)

    public func encoded() -> Data {
        switch self {
        case let .pierceFirewall(token): return MessageWriter.frame8(code: 0) { $0.u32(token) }
        case let .peerInit(username, type, token):
            return MessageWriter.frame8(code: 1) {
                $0.string(username)
                $0.string(type)
                $0.u32(token)
            }
        }
    }

    public static func decode(_ frame: Data) throws -> PeerInitMessage {
        var r = MessageReader(frame)
        switch try r.u8() {
        case 0: return .pierceFirewall(token: try r.u32())
        case 1:
            let user = try r.string()
            let type = try r.string()
            let token = (try? r.u32()) ?? 0
            return .peerInit(username: user, type: type, token: token)
        case let code: throw WireError.corrupt("unknown peer init code \(code)")
        }
    }
}

// MARK: - Peer

public enum PeerMessage {
    case sharedFileListRequest
    case sharedFileListResponse(public: [SharedDirectory], private: [SharedDirectory])
    case fileSearchResponse(SearchResponse)
    case userInfoRequest
    case userInfoResponse(UserInfo)
    case folderContentsRequest(token: UInt32, folder: String)
    case folderContentsResponse(token: UInt32, folder: String, directories: [SharedDirectory])
    case transferRequest(direction: UInt32, token: UInt32, filename: String, size: UInt64?)
    /// Our answer to a TransferRequest (or a peer's to ours): allowed, or the reason why not.
    case transferResponse(token: UInt32, allowed: Bool, size: UInt64?, reason: String?)
    case queueUpload(filename: String)
    case placeInQueueResponse(filename: String, place: UInt32)
    case uploadFailed(filename: String)
    case uploadDenied(filename: String, reason: String)
    case placeInQueueRequest(filename: String)
    case unknown(code: UInt32)

    public func encoded() -> Data {
        switch self {
        case .sharedFileListRequest: return MessageWriter.frame(code: 4)
        case let .sharedFileListResponse(pub, priv):
            var body = MessageWriter()
            Self.writeDirectories(pub, into: &body)
            body.u32(0)
            Self.writeDirectories(priv, into: &body)
            let packed = Zlib.compress(body.data)
            return MessageWriter.frame(code: 5) { $0.raw(packed) }
        case let .fileSearchResponse(r):
            var body = MessageWriter()
            body.string(r.username)
            body.u32(r.token)
            Self.writeFiles(r.files, into: &body)
            body.bool(r.slotFree)
            body.u32(r.averageSpeed)
            body.u32(r.queueLength)
            body.u32(0)
            Self.writeFiles(r.privateFiles, into: &body)
            let packed = Zlib.compress(body.data)
            return MessageWriter.frame(code: 9) { $0.raw(packed) }
        case .userInfoRequest: return MessageWriter.frame(code: 15)
        case let .userInfoResponse(info):
            return MessageWriter.frame(code: 16) {
                $0.string(info.description)
                if let picture = info.picture, !picture.isEmpty {
                    $0.bool(true)
                    $0.bytes(picture)
                } else {
                    $0.bool(false)
                }
                $0.u32(info.totalUploads)
                $0.u32(info.queueSize)
                $0.bool(info.slotsFree)
                // Upload permissions: no one may upload to us (we don't accept pushed files).
                $0.u32(0)
            }
        case let .folderContentsRequest(token, folder):
            return MessageWriter.frame(code: 36) {
                $0.u32(token)
                $0.string(folder)
            }
        case let .folderContentsResponse(token, folder, directories):
            var body = MessageWriter()
            body.u32(token)
            body.string(folder)
            Self.writeDirectories(directories, into: &body)
            let packed = Zlib.compress(body.data)
            return MessageWriter.frame(code: 37) { $0.raw(packed) }
        case let .transferRequest(direction, token, filename, size):
            return MessageWriter.frame(code: 40) {
                $0.u32(direction)
                $0.u32(token)
                $0.string(filename)
                if direction == 1 { $0.u64(size ?? 0) }
            }
        case let .transferResponse(token, allowed, size, reason):
            return MessageWriter.frame(code: 41) {
                $0.u32(token)
                $0.bool(allowed)
                if allowed, let size { $0.u64(size) }
                if !allowed { $0.string(reason ?? TransferRejection.cancelled) }
            }
        case let .queueUpload(filename): return MessageWriter.frame(code: 43) { $0.string(filename) }
        case let .placeInQueueResponse(filename, place):
            return MessageWriter.frame(code: 44) {
                $0.string(filename)
                $0.u32(place)
            }
        case let .uploadFailed(filename): return MessageWriter.frame(code: 46) { $0.string(filename) }
        case let .uploadDenied(filename, reason):
            return MessageWriter.frame(code: 50) {
                $0.string(filename)
                $0.string(reason)
            }
        case let .placeInQueueRequest(filename): return MessageWriter.frame(code: 51) { $0.string(filename) }
        case let .unknown(code): return MessageWriter.frame(code: code)
        }
    }

    public static func decode(_ frame: Data) throws -> PeerMessage {
        var r = MessageReader(frame)
        let code = try r.u32()
        switch code {
        case 4: return .sharedFileListRequest
        case 5:
            var z = MessageReader(try Zlib.decompress(r.rest()))
            let pub = try readDirectories(&z)
            var priv: [SharedDirectory] = []
            if z.remaining >= 4 {
                _ = try z.u32()
                if z.remaining >= 4 { priv = try readDirectories(&z) }
            }
            return .sharedFileListResponse(public: pub, private: priv)
        case 9:
            var z = MessageReader(try Zlib.decompress(r.rest()))
            let user = try z.string()
            let token = try z.u32()
            let files = try readFiles(&z)
            let slotFree = try z.bool()
            let speed = try z.u32()
            let queue = try z.u32()
            var priv: [SharedFileEntry] = []
            if z.remaining >= 8 {
                _ = try z.u32()
                priv = try readFiles(&z)
            }
            return .fileSearchResponse(SearchResponse(username: user, token: token, files: files, privateFiles: priv, slotFree: slotFree, averageSpeed: speed, queueLength: queue))
        case 15: return .userInfoRequest
        case 16:
            let description = try r.string()
            let picture = try r.bool() ? try r.bytes() : nil
            let total = try r.u32(), queue = try r.u32()
            let free = try r.bool()
            return .userInfoResponse(UserInfo(description: description, picture: picture, totalUploads: total, queueSize: queue, slotsFree: free))
        case 36:
            let token = try r.u32()
            return .folderContentsRequest(token: token, folder: try r.string())
        case 37:
            var z = MessageReader(try Zlib.decompress(r.rest()))
            let token = try z.u32()
            let folder = try z.string()
            return .folderContentsResponse(token: token, folder: folder, directories: try readDirectories(&z))
        case 40:
            let direction = try r.u32()
            let token = try r.u32()
            let filename = try r.string()
            let size = direction == 1 && r.remaining >= 8 ? try r.u64() : nil
            return .transferRequest(direction: direction, token: token, filename: filename, size: size)
        case 41:
            let token = try r.u32()
            let allowed = try r.bool()
            if allowed {
                return .transferResponse(token: token, allowed: true, size: r.remaining >= 8 ? try r.u64() : nil, reason: nil)
            }
            return .transferResponse(token: token, allowed: false, size: nil, reason: r.atEnd ? nil : try r.string())
        case 43: return .queueUpload(filename: try r.string())
        case 44:
            let filename = try r.string()
            return .placeInQueueResponse(filename: filename, place: try r.u32())
        case 46: return .uploadFailed(filename: try r.string())
        case 50:
            let filename = try r.string()
            return .uploadDenied(filename: filename, reason: r.atEnd ? "" : try r.string())
        case 51: return .placeInQueueRequest(filename: try r.string())
        default: return .unknown(code: code)
        }
    }

    // File lists are capped: a hostile count must not make us loop or allocate without end.
    static let maxEntries = 2_000_000

    static func writeFiles(_ files: [SharedFileEntry], into w: inout MessageWriter) {
        w.u32(UInt32(files.count))
        for f in files {
            w.u8(1)
            w.string(f.path)
            w.u64(f.size)
            w.string(f.fileExtension)
            let pairs = f.attributes.pairs
            w.u32(UInt32(pairs.count))
            for (code, value) in pairs {
                w.u32(code)
                w.u32(value)
            }
        }
    }

    static func readFiles(_ r: inout MessageReader) throws -> [SharedFileEntry] {
        let n = Int(try r.u32())
        guard n <= maxEntries else { throw WireError.tooLarge(n) }
        var out: [SharedFileEntry] = []
        out.reserveCapacity(min(n, 10_000))
        for _ in 0..<n {
            _ = try r.u8()
            let path = try r.string()
            let size = try r.u64()
            let ext = try r.string()
            let count = min(Int(try r.u32()), 64)
            var attributes = FileAttributes()
            for _ in 0..<count {
                let code = try r.u32()
                attributes.set(code: code, value: try r.u32())
            }
            out.append(SharedFileEntry(path: path, size: size, fileExtension: ext, attributes: attributes))
        }
        return out
    }

    static func writeDirectories(_ dirs: [SharedDirectory], into w: inout MessageWriter) {
        w.u32(UInt32(dirs.count))
        for d in dirs {
            w.string(d.path)
            // Files in a share list carry only their name; the folder gives the rest.
            writeFiles(d.files.map { SharedFileEntry(path: $0.name, size: $0.size, fileExtension: $0.fileExtension, attributes: $0.attributes) }, into: &w)
        }
    }

    static func readDirectories(_ r: inout MessageReader) throws -> [SharedDirectory] {
        let n = Int(try r.u32())
        guard n <= maxEntries else { throw WireError.tooLarge(n) }
        var out: [SharedDirectory] = []
        for _ in 0..<n {
            let path = try r.string()
            // Names in share lists are relative to their folder: make them full paths.
            let files = try readFiles(&r).map { file -> SharedFileEntry in
                var f = file
                f.path = path.isEmpty ? file.path : path + "\\" + file.path
                return f
            }
            out.append(SharedDirectory(path: path, files: files))
        }
        return out
    }
}

// MARK: - Distributed

public enum DistributedMessage: Equatable {
    case ping
    case search(username: String, token: UInt32, query: String)
    case branchLevel(Int32)
    case branchRoot(String)
    case embedded(code: UInt8, body: Data)
    case unknown(code: UInt8)

    public static func decode(_ frame: Data) throws -> DistributedMessage {
        var r = MessageReader(frame)
        let code = try r.u8()
        return try decode(code: code, body: r.rest())
    }

    public static func decode(code: UInt8, body: Data) throws -> DistributedMessage {
        var r = MessageReader(body)
        switch code {
        case 0: return .ping
        case 3:
            guard try r.u32() == 49 else { throw WireError.corrupt("bad distributed search identifier") }
            let user = try r.string()
            let token = try r.u32()
            return .search(username: user, token: token, query: try r.string())
        case 4: return .branchLevel(try r.i32())
        case 5: return .branchRoot(try r.string())
        case 93:
            let inner = try r.u8()
            return .embedded(code: inner, body: r.rest())
        default: return .unknown(code: code)
        }
    }
}

// What the network talks about: users, shared files, search results.

import Foundation

public enum UserStatus: UInt32, Codable, Sendable {
    case offline = 0
    case away = 1
    case online = 2
}

/// File attributes (https://nicotine-plus.org/doc/SLSKPROTOCOL.html#file-attribute-types).
public struct FileAttributes: Codable, Hashable, Sendable {
    public var bitrate: UInt32?
    public var duration: UInt32?
    public var vbr: Bool?
    public var sampleRate: UInt32?
    public var bitDepth: UInt32?

    public init(bitrate: UInt32? = nil, duration: UInt32? = nil, vbr: Bool? = nil, sampleRate: UInt32? = nil, bitDepth: UInt32? = nil) {
        self.bitrate = bitrate
        self.duration = duration
        self.vbr = vbr
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
    }

    public var isEmpty: Bool { bitrate == nil && duration == nil && vbr == nil && sampleRate == nil && bitDepth == nil }

    /// The (code, value) pairs, in code order.
    var pairs: [(UInt32, UInt32)] {
        var out: [(UInt32, UInt32)] = []
        if let bitrate { out.append((0, bitrate)) }
        if let duration { out.append((1, duration)) }
        if let vbr { out.append((2, vbr ? 1 : 0)) }
        if let sampleRate { out.append((4, sampleRate)) }
        if let bitDepth { out.append((5, bitDepth)) }
        return out
    }

    mutating func set(code: UInt32, value: UInt32) {
        switch code {
        case 0: bitrate = value
        case 1: duration = value
        case 2: vbr = value != 0
        case 4: sampleRate = value
        case 5: bitDepth = value
        default: break
        }
    }
}

/// A file as peers describe it: its full virtual path (folders separated by backslashes), size,
/// extension and attributes.
public struct SharedFileEntry: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var size: UInt64
    public var fileExtension: String
    public var attributes: FileAttributes

    public init(path: String, size: UInt64, fileExtension: String = "", attributes: FileAttributes = FileAttributes()) {
        self.path = path
        self.size = size
        self.fileExtension = fileExtension
        self.attributes = attributes
    }

    public var id: String { path }

    /// The file's own name (after the last backslash or slash).
    public var name: String { SoulseekPath.lastComponent(path) }

    /// Its folder's path (without the file name).
    public var folder: String { SoulseekPath.parent(path) }

    /// The extension, from the name when the peer left it blank (SoulseekQt always does).
    public var resolvedExtension: String {
        if !fileExtension.isEmpty { return fileExtension.lowercased() }
        let name = self.name
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    public var isLossless: Bool {
        ["flac", "wav", "aiff", "aif", "alac", "ape", "wv", "dsf", "dff"].contains(resolvedExtension)
            || (attributes.bitDepth != nil && attributes.bitrate == nil)
    }
}

/// Soulseek paths use backslashes (Windows heritage); some clients send slashes.
public enum SoulseekPath {
    static func components(_ path: String) -> [Substring] {
        path.split(whereSeparator: { $0 == "\\" || $0 == "/" })
    }

    public static func lastComponent(_ path: String) -> String {
        components(path).last.map(String.init) ?? path
    }

    public static func parent(_ path: String) -> String {
        guard let cut = path.lastIndex(where: { $0 == "\\" || $0 == "/" }) else { return "" }
        return String(path[..<cut])
    }

    /// A name safe to use for a local file or folder: no separators, no "..", no control
    /// characters, never empty. Peers choose these names: they are untrusted.
    public static func safeLocalName(_ name: String) -> String {
        var cleaned = String(name.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || "/\\:".unicodeScalars.contains(scalar) {
                return "_"
            }
            return Character(scalar)
        })
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "fichier" }
        return String(cleaned.prefix(200))
    }
}

/// A folder of a shared file list.
public struct SharedDirectory: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var files: [SharedFileEntry]

    public init(path: String, files: [SharedFileEntry]) {
        self.path = path
        self.files = files
    }

    public var id: String { path }
}

/// A peer's answer to one of our searches.
public struct SearchResponse: Hashable, Sendable {
    public var username: String
    public var token: UInt32
    public var files: [SharedFileEntry]
    public var privateFiles: [SharedFileEntry]
    public var slotFree: Bool
    public var averageSpeed: UInt32
    public var queueLength: UInt32

    public init(username: String, token: UInt32, files: [SharedFileEntry], privateFiles: [SharedFileEntry] = [], slotFree: Bool, averageSpeed: UInt32, queueLength: UInt32) {
        self.username = username
        self.token = token
        self.files = files
        self.privateFiles = privateFiles
        self.slotFree = slotFree
        self.averageSpeed = averageSpeed
        self.queueLength = queueLength
    }
}

/// What a peer says about itself (UserInfoResponse).
public struct UserInfo: Hashable, Sendable {
    public var description: String
    public var picture: Data?
    public var totalUploads: UInt32
    public var queueSize: UInt32
    public var slotsFree: Bool
}

/// The server's stats for a user.
public struct UserStats: Hashable, Sendable {
    public var averageSpeed: UInt32
    public var uploads: UInt32
    public var files: UInt32
    public var dirs: UInt32
}

public enum ConnectionType: String, Sendable {
    case peer = "P"
    case file = "F"
    case distributed = "D"
}

public enum TransferRejection {
    public static let cancelled = "Cancelled"
    public static let queued = "Queued"
    public static let fileNotShared = "File not shared."
    public static let fileReadError = "File read error."
}

/// An IPv4 address as Soulseek sends it: a uint32 whose most significant byte comes first.
public func ipString(_ v: UInt32) -> String {
    "\(v >> 24 & 0xff).\(v >> 16 & 0xff).\(v >> 8 & 0xff).\(v & 0xff)"
}

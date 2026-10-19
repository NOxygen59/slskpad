// Downloads and uploads, as the app shows them.

import Foundation

public enum TransferDirection: String, Codable, Sendable {
    case download
    case upload
}

public enum TransferState: Codable, Hashable, Sendable {
    /// Waiting for us (a free upload slot, or the network).
    case waiting
    /// Reaching the peer.
    case connecting
    /// The peer has queued it; `place` when they told us.
    case queuedRemotely(place: UInt32?)
    /// The peer is about to send (or we are about to send).
    case initializing
    case transferring
    case completed
    case failed(String)
    /// Refused by the peer, with their reason.
    case denied(String)
    case cancelled

    /// Finished one way or another (nothing more will happen unless retried).
    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .denied, .cancelled: return true
        default: return false
        }
    }

    public var canRetry: Bool {
        switch self {
        case .failed, .denied, .cancelled: return true
        default: return false
        }
    }
}

public struct Transfer: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var direction: TransferDirection
    public var username: String
    /// The file's path on the uploader's side, as Soulseek names it.
    public var remotePath: String
    public var size: UInt64
    public var transferred: UInt64
    public var state: TransferState
    /// Where a finished download is.
    public var localURL: URL?
    /// Bytes per second while transferring.
    public var speed: Double
    public var addedAt: Date
    public var updatedAt: Date

    public init(direction: TransferDirection, username: String, remotePath: String, size: UInt64, state: TransferState = .waiting) {
        self.id = UUID()
        self.direction = direction
        self.username = username
        self.remotePath = remotePath
        self.size = size
        self.transferred = 0
        self.state = state
        self.localURL = nil
        self.speed = 0
        self.addedAt = Date()
        self.updatedAt = Date()
    }

    public var name: String { SoulseekPath.lastComponent(remotePath) }
    public var folderName: String { SoulseekPath.lastComponent(SoulseekPath.parent(remotePath)) }

    public var progress: Double {
        guard size > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(transferred) / Double(size))
    }
}

public struct PrivateMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var username: String
    public var text: String
    public var date: Date
    public var incoming: Bool

    public init(username: String, text: String, date: Date = Date(), incoming: Bool) {
        self.id = UUID()
        self.username = username
        self.text = text
        self.date = date
        self.incoming = incoming
    }
}

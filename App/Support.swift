// Small helpers: the password in the Keychain, number formatting, the app's folders.

import Foundation
import Security

/// Secrets kept in the Keychain, on this device only (never in iCloud Keychain or a backup).
enum Keychain {
    static let account = "com.slskpad.account"
    static let proxy = "com.slskpad.proxy"

    static func password(for user: String, service: String = account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for user: String, service: String = account) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(for user: String, service: String = account) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
        ] as CFDictionary)
    }
}

enum Format {
    static func bytes(_ n: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    static func duration(_ seconds: UInt32) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "FLAC 16/44.1", "320 kbps", "VBR 245 kbps"…
    static func quality(_ f: SharedFileEntry) -> String {
        let a = f.attributes
        var parts: [String] = []
        let ext = f.resolvedExtension.uppercased()
        if let depth = a.bitDepth, let rate = a.sampleRate {
            let khz = Double(rate) / 1000
            parts.append("\(ext.isEmpty ? "" : ext + " ")\(depth)/\(khz.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(khz)) : String(format: "%.1f", khz))")
        } else if let bitrate = a.bitrate {
            parts.append((a.vbr == true ? "VBR " : "") + "\(bitrate) kbps")
        } else if !ext.isEmpty {
            parts.append(ext)
        }
        return parts.joined(separator: " · ")
    }

    static func timeRemaining(_ t: Transfer) -> String? {
        guard t.speed > 1, t.size > t.transferred else { return nil }
        let seconds = Double(t.size - t.transferred) / t.speed
        guard seconds.isFinite, seconds < 360_000 else { return nil }
        return duration(UInt32(seconds))
    }
}

/// Where things live. Downloads and shares are in Documents, which the Files app shows as
/// On My iPad › Slskpad.
enum Folders {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var downloads: URL { documents.appendingPathComponent("Téléchargements", isDirectory: true) }
    static var shares: URL { documents.appendingPathComponent("Partages", isDirectory: true) }

    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Slskpad", isDirectory: true)
    }

    static var incomplete: URL { support.appendingPathComponent("Incomplets", isDirectory: true) }

    static func prepare() {
        for url in [downloads, shares, support, incomplete] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// Keeps the app's files out of iCloud and computer backups (or lets them in again).
    static func excludeFromBackups(_ exclude: Bool) {
        for var url in [downloads, shares, support] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = exclude
            try? url.setResourceValues(values)
        }
    }

    /// Opens a folder in the Files app.
    static func filesAppURL(for url: URL) -> URL? {
        URL(string: "shareddocuments://" + (url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path))
    }
}

extension TransferState {
    var label: String {
        switch self {
        case .waiting: return "En attente"
        case .connecting: return "Connexion…"
        case let .queuedRemotely(place): return place.map { "En file (\($0))" } ?? "En file chez le pair"
        case .initializing: return "Démarrage…"
        case .transferring: return "En cours"
        case .completed: return "Terminé"
        case let .failed(why): return why
        case let .denied(why): return "Refusé : \(why)"
        case .cancelled: return "Annulé"
        }
    }
}

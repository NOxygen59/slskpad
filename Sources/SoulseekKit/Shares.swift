// The files we share: an index of a local folder, under a virtual root name peers see.

import Foundation

public struct ShareIndex: Sendable {
    /// Virtual path (as peers see it) → local file and its entry.
    private var byPath: [String: (url: URL, entry: SharedFileEntry)] = [:]
    /// Lowercased virtual path, for searching.
    private var searchable: [(lowered: String, entry: SharedFileEntry)] = []
    public private(set) var directories: [SharedDirectory] = []

    public init() {}

    public var fileCount: Int { searchable.count }
    public var directoryCount: Int { directories.count }

    /// Indexes every file under `folder` (hidden files and partial downloads left out), as
    /// `virtualRoot\sub\file`.
    public static func scan(folder: URL, virtualRoot: String) -> ShareIndex {
        var index = ShareIndex()
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return index
        }
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        var byFolder: [String: [SharedFileEntry]] = [:]
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { continue }
            if url.pathExtension == "part" { continue }
            let parts = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { continue }
            let relative = parts.dropFirst(base.count)
            let path = ([virtualRoot] + relative).joined(separator: "\\")
            let entry = SharedFileEntry(path: path, size: UInt64(values.fileSize ?? 0), fileExtension: url.pathExtension.lowercased())
            index.byPath[path] = (url, entry)
            index.searchable.append((path.lowercased(), entry))
            byFolder[entry.folder, default: []].append(entry)
        }
        index.directories = byFolder.keys.sorted().map { SharedDirectory(path: $0, files: byFolder[$0, default: []].sorted { $0.path < $1.path }) }
        return index
    }

    /// The local file behind a virtual path a peer asked for, only if we share exactly that path.
    public func localFile(for path: String) -> URL? {
        (byPath[path] ?? byPath[path.replacingOccurrences(of: "/", with: "\\")])?.url
    }

    public func entry(for path: String) -> SharedFileEntry? {
        (byPath[path] ?? byPath[path.replacingOccurrences(of: "/", with: "\\")])?.entry
    }

    /// Files matching a Soulseek query: every word must appear in the path (case-insensitive),
    /// words starting with "-" must not, and paths containing an excluded phrase never match.
    public func search(_ query: String, excludedPhrases: [String] = [], limit: Int = 100) -> [SharedFileEntry] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let include = words.filter { !$0.hasPrefix("-") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "*")) }.filter { !$0.isEmpty }
        let exclude = words.filter { $0.hasPrefix("-") && $0.count > 1 }.map { String($0.dropFirst()) }
        guard !include.isEmpty else { return [] }
        let banned = excludedPhrases.map { $0.lowercased() }.filter { !$0.isEmpty }
        var out: [SharedFileEntry] = []
        for (lowered, entry) in searchable {
            guard include.allSatisfy({ lowered.contains($0) }),
                  !exclude.contains(where: { lowered.contains($0) }),
                  !banned.contains(where: { lowered.contains($0) }) else { continue }
            out.append(entry)
            if out.count >= limit { break }
        }
        return out
    }

    /// The contents of `folder` and its subfolders.
    public func folderContents(_ folder: String) -> [SharedDirectory] {
        let prefix = folder + "\\"
        return directories.filter { $0.path == folder || $0.path.hasPrefix(prefix) }
    }
}

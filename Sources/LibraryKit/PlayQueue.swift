// What plays next: the queue, shuffle and repeat.

import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off, all, one
}

public struct PlayQueue: Codable, Equatable, Sendable {
    /// Track ids in play order.
    public private(set) var items: [String] = []
    /// The order before shuffling, to go back to.
    private var unshuffled: [String] = []
    public private(set) var index: Int?
    public private(set) var shuffled = false
    public var repeatMode = RepeatMode.off

    public init() {}

    public var current: String? { index.flatMap { items.indices.contains($0) ? items[$0] : nil } }
    public var upcoming: ArraySlice<String> { index.map { items.suffix(from: min($0 + 1, items.count)) } ?? items[...] }
    public var isEmpty: Bool { items.isEmpty }

    /// Plays `ids` from `start`; shuffled, `start` plays first and the rest comes in random order.
    public mutating func start<G: RandomNumberGenerator>(_ ids: [String], at start: Int = 0, shuffle: Bool = false, using rng: inout G) {
        unshuffled = ids
        items = ids
        index = ids.isEmpty ? nil : min(max(start, 0), ids.count - 1)
        shuffled = false
        if shuffle { setShuffle(true, using: &rng) }
    }

    public mutating func start(_ ids: [String], at start: Int = 0, shuffle: Bool = false) {
        var rng = SystemRandomNumberGenerator()
        self.start(ids, at: start, shuffle: shuffle, using: &rng)
    }

    /// Shuffling keeps the current track playing and mixes the rest; unshuffling goes back to the
    /// original order, still at the current track.
    public mutating func setShuffle<G: RandomNumberGenerator>(_ on: Bool, using rng: inout G) {
        guard on != shuffled else { return }
        let now = current
        if on {
            unshuffled = items
            var rest = items
            if let i = index { rest.remove(at: i) }
            rest.shuffle(using: &rng)
            items = (now.map { [$0] } ?? []) + rest
            index = now == nil ? (items.isEmpty ? nil : 0) : 0
        } else {
            // Tracks added while shuffled stay, after the original ones.
            let extra = items.filter { !unshuffled.contains($0) }
            items = unshuffled.filter { items.contains($0) } + extra
            index = now.flatMap { items.firstIndex(of: $0) } ?? (items.isEmpty ? nil : 0)
        }
        shuffled = on
    }

    public mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    /// The next track. `automatic` (the current one ended) repeats it in repeat-one; at the end,
    /// repeat-all starts over, otherwise nothing more plays.
    @discardableResult
    public mutating func next(automatic: Bool) -> String? {
        guard let i = index, !items.isEmpty else { return nil }
        if automatic && repeatMode == .one { return current }
        if i + 1 < items.count {
            index = i + 1
        } else if repeatMode != .off {
            index = 0
        } else {
            return nil
        }
        return current
    }

    @discardableResult
    public mutating func previous() -> String? {
        guard let i = index, !items.isEmpty else { return nil }
        if i > 0 {
            index = i - 1
        } else if repeatMode == .all {
            index = items.count - 1
        }
        return current
    }

    public mutating func jump(to i: Int) {
        guard items.indices.contains(i) else { return }
        index = i
    }

    /// Right after the current track.
    public mutating func playNext(_ ids: [String]) {
        guard let i = index else { return append(ids) }
        items.insert(contentsOf: ids, at: i + 1)
        unshuffled.append(contentsOf: ids)
    }

    public mutating func append(_ ids: [String]) {
        items.append(contentsOf: ids)
        unshuffled.append(contentsOf: ids)
        if index == nil, !items.isEmpty { index = 0 }
    }

    /// Moves items (positions in `items`), keeping the current track current.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let now = index.map { items[$0] }
        let nowIndex = index
        var moving: [(Int, String)] = source.sorted().map { ($0, items[$0]) }
        moving = moving.filter { items.indices.contains($0.0) }
        let insertAt = destination - source.filter { $0 < destination }.count
        for i in source.sorted(by: >) where items.indices.contains(i) { items.remove(at: i) }
        items.insert(contentsOf: moving.map(\.1), at: min(max(insertAt, 0), items.count))
        if let nowIndex, source.contains(nowIndex) {
            index = insertAt + (moving.firstIndex { $0.0 == nowIndex } ?? 0)
        } else if let now {
            index = items.firstIndex(of: now)
        }
    }

    public mutating func remove(atOffsets offsets: IndexSet) {
        let now = current
        let removingCurrent = index.map { offsets.contains($0) } ?? false
        let removed = offsets.filter { items.indices.contains($0) }.map { items[$0] }
        for i in offsets.sorted(by: >) where items.indices.contains(i) { items.remove(at: i) }
        for id in removed {
            if let u = unshuffled.firstIndex(of: id) { unshuffled.remove(at: u) }
        }
        if items.isEmpty {
            index = nil
        } else if removingCurrent, let old = index {
            index = min(old - offsets.filter { $0 < old }.count, items.count - 1)
        } else if let now {
            index = items.firstIndex(of: now)
        }
    }

    public mutating func clearUpcoming() {
        guard let i = index else { return }
        items.removeSubrange((i + 1)...)
        unshuffled = unshuffled.filter { items.contains($0) }
    }

    public mutating func clear() {
        self = PlayQueue()
    }
}

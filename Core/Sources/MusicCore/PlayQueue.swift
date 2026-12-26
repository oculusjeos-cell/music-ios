import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable { case off, all, one }

/// The play order. Songs the user queues by hand always play before the rest of the list.
public struct PlayQueue: Equatable, Sendable {
    public private(set) var history: [UUID] = []
    public private(set) var current: UUID?
    public private(set) var manual: [UUID] = []
    public private(set) var upcoming: [UUID] = []
    public private(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off
    private var source: [UUID] = []

    public init() {}

    public var upNext: [UUID] { manual + upcoming }

    public mutating func play(_ tracks: [UUID], startingAt index: Int = 0) {
        guard tracks.indices.contains(index) else { return }
        source = tracks
        history = Array(tracks[..<index])
        current = tracks[index]
        upcoming = Array(tracks[(index + 1)...])
        if isShuffled {
            upcoming = (history + upcoming).shuffled()
            history = []
        }
    }

    public mutating func playNext(_ track: UUID) { manual.insert(track, at: 0) }
    public mutating func addToQueue(_ track: UUID) { manual.append(track) }

    /// Appends songs picked by the recommender when a list is about to run out.
    public mutating func extend(with tracks: [UUID]) {
        upcoming += tracks
        source += tracks
    }

    public mutating func setShuffle(_ on: Bool) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on {
            upcoming.shuffle()
        } else if let current, let index = source.firstIndex(of: current) {
            upcoming = Array(source[(index + 1)...])
        }
    }

    /// Notes that the order is a shuffled one already, without changing it.
    public mutating func markShuffled() { isShuffled = true }

    /// `ended` is true when the song finished by itself, which is the only time repeat-one applies.
    @discardableResult
    public mutating func advance(ended: Bool = false) -> UUID? {
        if ended, repeatMode == .one { return current }
        if let current { history.append(current) }
        if !manual.isEmpty {
            current = manual.removeFirst()
        } else if !upcoming.isEmpty {
            current = upcoming.removeFirst()
        } else if repeatMode != .off, !source.isEmpty {
            let order = isShuffled ? source.shuffled() : source
            current = order[0]
            upcoming = Array(order.dropFirst())
        } else {
            current = nil
        }
        return current
    }

    /// Catches up after a player moved on by itself, for example while the app was asleep.
    /// Returns the songs that were passed, or nil if `track` is not ahead in the queue.
    public mutating func jump(to track: UUID) -> [UUID]? {
        guard let index = upNext.firstIndex(of: track) else { return nil }
        let passed = (current.map { [$0] } ?? []) + upNext[..<index]
        for _ in 0...index { advance() }
        return passed
    }

    @discardableResult
    public mutating func goBack() -> UUID? {
        guard let previous = history.popLast() else { return current }
        if let current { upcoming.insert(current, at: 0) }
        current = previous
        return current
    }

    public mutating func removeUpNext(at offset: Int) {
        if offset < manual.count { manual.remove(at: offset) }
        else if offset - manual.count < upcoming.count { upcoming.remove(at: offset - manual.count) }
    }

    public mutating func moveUpNext(from offset: Int, to target: Int) {
        var all = upNext
        guard all.indices.contains(offset), (0...all.count).contains(target) else { return }
        let song = all.remove(at: offset)
        all.insert(song, at: target > offset ? target - 1 : target)
        // Songs dragged into the hand-picked part join it, and songs dragged out leave it.
        let boundary = manual.count
        let kept = boundary - (offset < boundary ? 1 : 0) + ((target > offset ? target - 1 : target) < boundary ? 1 : 0)
        manual = Array(all[..<kept])
        upcoming = Array(all[kept...])
    }

    public mutating func forget(_ track: UUID) {
        history.removeAll { $0 == track }
        manual.removeAll { $0 == track }
        upcoming.removeAll { $0 == track }
        source.removeAll { $0 == track }
        if current == track { current = nil }
    }
}

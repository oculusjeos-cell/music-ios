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
    /// The list being played, in its own order.
    public private(set) var source: [UUID] = []
    /// Songs smart shuffle mixed in. They aren't part of the list.
    public private(set) var suggested: Set<UUID> = []
    /// What was really heard from this list, so turning shuffle on doesn't bring it back.
    private var heard: Set<UUID> = []

    public typealias Order = ([UUID]) -> [UUID]

    public init() {}

    public var upNext: [UUID] { manual + upcoming }

    /// `order` shuffles, when shuffle is on.
    public mutating func play(_ tracks: [UUID], startingAt index: Int = 0, order: Order = { $0.shuffled() }) {
        guard tracks.indices.contains(index) else { return }
        source = tracks
        suggested = []
        heard = []
        history = Array(tracks[..<index])
        current = tracks[index]
        upcoming = Array(tracks[(index + 1)...])
        if isShuffled {
            upcoming = order((history + upcoming).filter { $0 != tracks[index] })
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

    public mutating func setShuffle(_ on: Bool, order: Order = { $0.shuffled() }) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on {
            // The songs before the one that was tapped weren't heard, so they take part too.
            let rest = source + upcoming.filter { !source.contains($0) }
            upcoming = order(rest.filter { $0 != current && !heard.contains($0) })
        } else {
            removeSuggestions()
            // A suggested song isn't in the list, so the list goes on after the last song that was.
            let last = ([current].compactMap { $0 } + history.reversed()).first { source.contains($0) }
            if let last, let anchor = source.firstIndex(of: last) { upcoming = Array(source[(anchor + 1)...]) }
        }
    }

    /// Mixes new songs in, one after every `spacing` songs of the list. The next song stays the same, so nothing jumps.
    public mutating func mixIn(_ tracks: [UUID], spacing: Int = 3) {
        let known = Set(source + upNext + history + [current].compactMap { $0 })
        var place = spacing - 1
        if let last = upcoming.lastIndex(where: { suggested.contains($0) }) { place = last + 1 + spacing }
        for track in tracks where !known.contains(track) {
            guard place <= upcoming.count else { break }
            upcoming.insert(track, at: place)
            suggested.insert(track)
            place += spacing + 1
        }
    }

    public mutating func removeSuggestions() {
        upcoming.removeAll { suggested.contains($0) }
    }

    /// Notes that the order is a shuffled one already, without changing it.
    public mutating func markShuffled() { isShuffled = true }

    /// `ended` is true when the song finished by itself, which is the only time repeat-one applies.
    @discardableResult
    public mutating func advance(ended: Bool = false, order: Order = { $0.shuffled() }) -> UUID? {
        if ended, repeatMode == .one { return current }
        if let current { history.append(current); heard.insert(current) }
        if !manual.isEmpty {
            current = manual.removeFirst()
        } else if !upcoming.isEmpty {
            current = upcoming.removeFirst()
        } else if repeatMode != .off, !source.isEmpty {
            heard = []
            let again = isShuffled ? order(source) : source
            current = again.first
            upcoming = Array(again.dropFirst())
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

    /// Makes `track` the current song because a player is playing it, wherever it is in the queue.
    /// Returns the songs that were passed if it was ahead.
    @discardableResult
    public mutating func follow(to track: UUID) -> [UUID]? {
        if let passed = jump(to: track) { return passed }
        if history.contains(track) {
            while current != track { goBack() }
        } else {
            playNext(track)
            advance()
        }
        return nil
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

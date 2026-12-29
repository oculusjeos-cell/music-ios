import Foundation

/// Remembers which of our songs each entry in another player's queue is.
/// That player can rename its entries, so the song itself is the second way to tell, and its name the third.
public struct PlayerLedger: Sendable {
    /// What the player says about one entry. Anything it doesn't say is empty.
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var song: String
        public var title: String
        public var artist: String

        public init(id: String, song: String = "", title: String = "", artist: String = "") {
            self.id = id
            self.song = song
            self.title = title
            self.artist = artist
        }
    }

    public private(set) var held: [(entry: Entry, track: UUID)] = []
    public var isEmpty: Bool { held.isEmpty }

    public init() {}
    public init(_ held: [(entry: Entry, track: UUID)]) { self.held = held }

    /// Which song an entry is, or nil if it is none of ours. When a song is held twice, the one from `current` on is meant.
    public func track(of entry: Entry, current: UUID? = nil) -> UUID? {
        let named = held.first { $0.entry.id == entry.id }
        if let named, entry.title.isEmpty || Self.same(named.entry.title, entry.title) { return named.track }
        let start = held.lastIndex { $0.track == current } ?? 0
        let order = held[start...] + held[..<start]
        if !entry.song.isEmpty, let match = order.first(where: { $0.entry.song == entry.song }) { return match.track }
        if !entry.title.isEmpty {
            let titled = order.filter { Self.same($0.entry.title, entry.title) }
            // The player may add the album to the artist.
            if let match = titled.first(where: { !$0.entry.artist.isEmpty && entry.artist.localizedCaseInsensitiveContains($0.entry.artist) }) { return match.track }
            if entry.artist.isEmpty, let match = titled.first { return match.track }
        }
        return named?.track
    }

    /// Takes over the player's own list after it changed, so that every song in it stays known under its newest id.
    public mutating func update(to entries: [Entry], added: [(entry: Entry, track: UUID)], current: UUID?) {
        let new = Dictionary(added.map { ($0.entry.id, $0) }, uniquingKeysWith: { a, _ in a })
        held = entries.compactMap { entry in
            if let known = new[entry.id] { return known }
            guard let track = track(of: entry, current: current) else { return nil }
            // What was known about the song is kept where the player leaves it out.
            let old = held.first { $0.track == track }?.entry
            return (Entry(id: entry.id, song: entry.song.isEmpty ? old?.song ?? "" : entry.song,
                          title: entry.title.isEmpty ? old?.title ?? "" : entry.title,
                          artist: old?.artist ?? entry.artist), track)
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
}

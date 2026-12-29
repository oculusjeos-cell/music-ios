import Foundation

/// One of the places a recording was released. The same recording is often on a single, an album and many compilations.
public struct SongCopy: Sendable {
    /// Whose release it is, best last.
    public enum Home: Int, Comparable, Sendable {
        /// A compilation or someone else's album.
        case elsewhere
        /// The artist's own "best of".
        case ownCollection
        case own
        public static func < (a: Home, b: Home) -> Bool { a.rawValue < b.rawValue }
    }

    public var track: Track
    public var home: Home
    public var isSingle: Bool
    public var isExplicit: Bool
    public var released: Date?

    public init(track: Track, home: Home, isSingle: Bool = false, isExplicit: Bool = false, released: Date? = nil) {
        self.track = track
        self.home = home
        self.isSingle = isSingle
        self.isExplicit = isExplicit
        self.released = released
    }

    public static func home(albumArtist: String, isCompilation: Bool, artist: String) -> Home {
        guard SongMatcher.artistsOverlap(albumArtist, artist) else { return .elsewhere }
        return isCompilation ? .ownCollection : .own
    }

    /// The copy to keep for a song: the same recording on the artist's own album, whatever else it is on.
    public static func best(_ copies: [SongCopy], for reference: SongReference) -> SongCopy? {
        let fitting = copies.compactMap { copy in SongMatcher.score(reference, copy.track) == nil ? nil : (copy, gap(reference, copy.track)) }
        // A longer or shorter cut is another recording, even on the right album.
        guard let closest = fitting.map(\.1).min() else { return nil }
        return fitting.filter { $0.1 <= closest + 3 }.map(\.0).max { isBetter($1, than: $0, for: reference) }
    }

    /// A better home for a song already in the library. Nil if it is best where it is.
    public static func move(_ current: SongCopy, among copies: [SongCopy], for reference: SongReference) -> SongCopy? {
        guard current.home != .own else { return nil }
        let name = SongMatcher.normalize(current.track.title)
        let same = copies.filter {
            $0.isExplicit == current.isExplicit && SongMatcher.normalize($0.track.title) == name && $0.home > current.home
                && SongMatcher.artistsOverlap($0.track.artist, current.track.artist) && gap(reference, $0.track) <= 3
        }
        return best(same, for: reference)
    }

    private static func gap(_ reference: SongReference, _ track: Track) -> Double {
        guard let wanted = reference.duration, wanted > 0, track.duration > 0 else { return 0 }
        return abs(wanted - track.duration)
    }

    private static func isBetter(_ a: SongCopy, than b: SongCopy, for reference: SongReference) -> Bool {
        if a.home != b.home { return a.home > b.home }
        let wanted = SongMatcher.albumName(reference.album)
        let hits = (!wanted.isEmpty && SongMatcher.albumName(a.track.album) == wanted, !wanted.isEmpty && SongMatcher.albumName(b.track.album) == wanted)
        if hits.0 != hits.1 { return hits.0 }
        if a.isExplicit != b.isExplicit { return a.isExplicit }
        if a.isSingle != b.isSingle { return !a.isSingle }
        let quality = (a.track.quality ?? .lossy, b.track.quality ?? .lossy)
        if quality.0 != quality.1 { return quality.0 > quality.1 }
        // The first release is the original, later ones are reissues.
        return (a.released ?? .distantFuture) < (b.released ?? .distantFuture)
    }
}

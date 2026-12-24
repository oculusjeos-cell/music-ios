import Foundation

/// What the user listens to most, summed up from Spotify's data file, stats.fm or this app's own plays.
public struct ListeningProfile: Codable, Equatable, Sendable {
    public enum Range: String, CaseIterable, Sendable { case month = "4 weeks", halfYear = "6 months", lifetime = "All time" }

    public struct Song: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var plays: Double
        public var seconds: TimeInterval
        /// Share of plays that were skipped, if known.
        public var skips: Double?
        public var duration: TimeInterval?
        /// Apple Music's own number for the song, if the source knows it.
        public var appleID: String?

        public init(title: String, artist: String, album: String = "", plays: Double, seconds: TimeInterval = 0, skips: Double? = nil,
                    duration: TimeInterval? = nil, appleID: String? = nil) {
            self.title = title
            self.artist = artist
            self.album = album
            self.plays = plays
            self.seconds = seconds
            self.skips = skips
            self.duration = duration
            self.appleID = appleID
        }

        public var key: String { ListeningProfile.key(title, artist) }
        public var reference: SongReference { SongReference(title: title, artist: artist, album: album, duration: duration) }
    }

    public struct Artist: Codable, Equatable, Sendable {
        public var name: String
        public var plays: Double
        public var seconds: TimeInterval
        public init(name: String, plays: Double, seconds: TimeInterval = 0) {
            self.name = name
            self.plays = plays
            self.seconds = seconds
        }
    }

    public struct Period: Codable, Equatable, Sendable {
        /// Most played first.
        public var songs: [Song] = []
        public var artists: [Artist] = []
        /// Everything heard, also songs too far down to be listed. 0 if not known.
        public var plays = 0
        public var seconds: TimeInterval = 0
        /// The source gave an order but no counts, so `plays` of each song is a guess that must not be shown.
        public var isRankOnly = false

        public init() {}
        public var isEmpty: Bool { songs.isEmpty && artists.isEmpty }
    }

    public var month = Period()
    public var halfYear = Period()
    public var lifetime = Period()
    public var lastListen: Date?

    public init() {}

    public subscript(range: Range) -> Period {
        get { switch range { case .month: month; case .halfYear: halfYear; case .lifetime: lifetime } }
        set { switch range { case .month: month = newValue; case .halfYear: halfYear = newValue; case .lifetime: lifetime = newValue } }
    }

    public var isEmpty: Bool { Range.allCases.allSatisfy { self[$0].isEmpty } }

    static func key(_ title: String, _ artist: String) -> String { "\(title.lowercased())|\(artist.lowercased())" }

    /// Sums up single listens. Periods count back from `now`, or from the last listen for a file that is some weeks old.
    public init(listens: [ImportedListen], now: Date? = nil, keep: Int = 1000) {
        guard let last = listens.map(\.date).max() else { return }
        lastListen = last
        let end = now ?? last
        for range in Range.allCases {
            let days: Double? = switch range { case .month: 28; case .halfYear: 182; case .lifetime: nil }
            let start = days.map { end.addingTimeInterval(-$0 * 86_400) } ?? .distantPast
            var songs: [String: Song] = [:], artists: [String: Artist] = [:], skips: [String: Double] = [:], heard: [String: Double] = [:], period = Period()
            for listen in listens where listen.date > start {
                // Half a minute counts as a play, as it does on Spotify.
                let play = listen.secondsPlayed >= 30 ? 1.0 : 0, key = Self.key(listen.song.title, listen.song.artist)
                songs[key, default: Song(title: listen.song.title, artist: listen.song.artist, album: listen.song.album, plays: 0)].plays += play
                songs[key]!.seconds += listen.secondsPlayed
                heard[key, default: 0] += 1
                if listen.skipped ?? (play == 0) { skips[key, default: 0] += 1 }
                artists[listen.song.artist.lowercased(), default: Artist(name: listen.song.artist, plays: 0)].plays += play
                artists[listen.song.artist.lowercased()]!.seconds += listen.secondsPlayed
                period.plays += Int(play)
                period.seconds += listen.secondsPlayed
            }
            for (key, count) in skips { songs[key]!.skips = count / heard[key]! }
            period.songs = Array(songs.values.filter { $0.plays > 0 }.sorted(by: Self.bySongPlays).prefix(keep))
            period.artists = Array(artists.values.filter { $0.plays > 0 }.sorted(by: Self.byArtistPlays).prefix(300))
            self[range] = period
        }
    }

    private static func bySongPlays(_ a: Song, _ b: Song) -> Bool { (a.plays, a.seconds, b.key) > (b.plays, b.seconds, a.key) }
    private static func byArtistPlays(_ a: Artist, _ b: Artist) -> Bool { (a.plays, a.seconds, b.name) > (b.plays, b.seconds, a.name) }

    /// Joins two sources that saw the same listening, so nothing is counted twice. `live` is current, `file` reaches furthest back.
    public static func joined(live: ListeningProfile?, file: ListeningProfile?) -> ListeningProfile {
        guard let live else { return file ?? ListeningProfile() }
        guard let file else { return live }
        var result = live
        if live.month.isEmpty { result.month = file.month }
        if live.halfYear.isEmpty { result.halfYear = file.halfYear }
        let isFuller = live.lifetime.isRankOnly || live.lifetime.isEmpty || file.lifetime.plays > live.lifetime.plays
        if isFuller, !file.lifetime.isEmpty { result.lifetime = file.lifetime }
        return result
    }

    /// Adds listening the other source could not see, such as plays in this app.
    public func adding(_ other: ListeningProfile) -> ListeningProfile {
        var result = self
        for range in Range.allCases where !other[range].isEmpty {
            var period = self[range]
            let more = other[range]
            if period.isEmpty { result[range] = more; continue }
            var songs = Dictionary(period.songs.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for song in more.songs {
                if songs[song.key] == nil { songs[song.key] = song } else { songs[song.key]!.plays += song.plays; songs[song.key]!.seconds += song.seconds }
            }
            var artists = Dictionary(period.artists.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            for artist in more.artists {
                let key = artist.name.lowercased()
                if artists[key] == nil { artists[key] = artist } else { artists[key]!.plays += artist.plays; artists[key]!.seconds += artist.seconds }
            }
            period.songs = songs.values.sorted(by: Self.bySongPlays)
            period.artists = artists.values.sorted(by: Self.byArtistPlays)
            period.plays += more.plays
            period.seconds += more.seconds
            result[range] = period
        }
        return result
    }

    /// How much each song and artist means to the user, 0...1. What was played lately counts most, old favorites still count.
    func weights() -> (songs: [(song: Song, weight: Double)], artists: [String: Double]) {
        let trust: [(Range, Double)] = [(.month, 1), (.halfYear, 0.9), (.lifetime, 0.75)]
        var songs: [String: (song: Song, weight: Double)] = [:], artists: [String: Double] = [:]
        for (range, share) in trust {
            // The square root keeps one song on repeat from dwarfing all the others. A thin month proves little.
            let period = self[range]
            let topSong = max(period.songs.map(\.plays).max() ?? 0, 5), topArtist = max(period.artists.map(\.plays).max() ?? 0, 10)
            for song in period.songs {
                let weight = share * (song.plays / topSong).squareRoot() * (1 - 0.6 * (song.skips ?? 0))
                if weight > songs[song.key]?.weight ?? 0 { songs[song.key] = (song, weight) }
            }
            for artist in period.artists {
                artists[SongMatcher.normalize(artist.name)] = max(artists[SongMatcher.normalize(artist.name)] ?? 0, share * (artist.plays / topArtist).squareRoot())
            }
        }
        return (songs.values.sorted { ($0.weight, $1.song.key) > ($1.weight, $0.song.key) }, artists)
    }

    /// The songs that say most about the user, best first.
    public func favorites(_ limit: Int) -> [Song] { weights().songs.prefix(limit).map(\.song) }
}

/// A listening profile tied to the songs in this app, ready for the recommender.
public struct Taste: Sendable {
    /// 0...1 for songs the user played before they came to this app, or since.
    public private(set) var songs: [UUID: Double] = [:]
    /// 0...1 for how much the user plays the song's artist.
    public private(set) var artists: [UUID: Double] = [:]
    public private(set) var genres: [String: Double] = [:]
    private var ids: [String: UUID] = [:]

    public init(profile: ListeningProfile, tracks: [Track]) {
        let weights = profile.weights(), matcher = SongMatcher(tracks: tracks)
        let byAppleID = Dictionary(tracks.compactMap { track in track.appleID.map { ($0, track.id) } }, uniquingKeysWith: { a, _ in a })
        let genreOf = Dictionary(tracks.map { ($0.id, $0.genre) }, uniquingKeysWith: { a, _ in a })
        for (song, weight) in weights.songs {
            guard let id = song.appleID.flatMap({ byAppleID[$0] }) ?? matcher.match(song.reference)?.id else { continue }
            ids[song.key] = id
            songs[id] = max(songs[id] ?? 0, weight)
            if let genre = genreOf[id] ?? nil { genres[genre.lowercased(), default: 0] += weight }
        }
        let top = genres.values.max() ?? 1
        genres = genres.mapValues { $0 / top }
        var known: [String: Double] = [:]
        for track in tracks {
            let weight = known[track.artist] ?? SongMatcher.artistNames(track.artist).union([SongMatcher.normalize(track.artist)]).compactMap { weights.artists[$0] }.max() ?? 0
            known[track.artist] = weight
            if weight > 0 { artists[track.id] = weight }
        }
    }

    /// The song in this app that a line of the profile stands for.
    public func trackID(of song: ListeningProfile.Song) -> UUID? { ids[song.key] }
}

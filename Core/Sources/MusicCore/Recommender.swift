import Foundation

/// Picks what to play next from the user's own listening. Everything runs on the phone.
///
/// Each song gets a score from: how the user treated it, its artist and its genre before (recent listens count
/// more); how well it fits the last few songs, including what was just skipped; the time of day it is usually
/// played; how tired of it the user is likely to be; and a bonus for songs it knows little about, sized by the
/// `adventure` dial. Songs are then put in an order that spaces artists out and keeps the energy smooth.
public struct Recommender {
    public struct Pick: Equatable, Sendable {
        public let trackID: UUID
        public let score: Double
        public let reason: String
    }

    public struct Request: Sendable {
        public var count: Int
        public var now: Date
        /// 0 plays only favorites, 1 mostly songs the user has rarely heard.
        public var adventure: Double
        /// A song, artist or mood to stay close to.
        public var seeds: [UUID]
        public var exclude: Set<UUID>
        public var calendar: Calendar

        public init(count: Int = 25, now: Date = Date(), adventure: Double = 0.35, seeds: [UUID] = [],
                    exclude: Set<UUID> = [], calendar: Calendar = .current) {
            self.count = count
            self.now = now
            self.adventure = min(max(adventure, 0), 1)
            self.seeds = seeds
            self.exclude = exclude
            self.calendar = calendar
        }
    }

    private struct Tally {
        var good = 0.0
        var total = 0.0
        /// The average reward, pulled toward `prior` until there is enough evidence.
        func mean(prior: Double, strength: Double) -> Double { (good + prior * strength) / (total + strength) }
    }

    private static let neutral = 0.55
    private static let halfLife: TimeInterval = 45 * 86_400
    private static let sessionGap: TimeInterval = 45 * 60

    private let tracks: [Track]
    private let byID: [UUID: Track]
    private let liked: Set<UUID>
    private let blocked: Set<UUID>
    private let events: [PlayEvent]
    private let neighbors: [UUID: Set<UUID>]
    private let known: Taste?

    /// Playlists that came through Spotify login are ignored, as Spotify's developer policy requires.
    public init(tracks: [Track], events: [PlayEvent], playlists: [Playlist], blocked: Set<UUID> = [], taste: Taste? = nil) {
        self.tracks = tracks
        known = taste
        self.blocked = blocked
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.events = events.sorted { $0.date < $1.date }
        let usable = playlists.filter { $0.origin != .spotifyLogin }
        liked = Set(usable.filter(\.isLikedSongs).flatMap { $0.entries.compactMap(\.trackID) })
        var neighbors: [UUID: Set<UUID>] = [:]
        // Very long lists say little about which songs belong together.
        for list in usable where !list.isLikedSongs && list.entries.count <= 200 {
            let ids = Set(list.entries.compactMap(\.trackID))
            for id in ids { neighbors[id, default: []].formUnion(ids) }
        }
        self.neighbors = neighbors
    }

    public func picks<G: RandomNumberGenerator>(_ request: Request, using random: inout G) -> [Pick] {
        var trackTally: [UUID: Tally] = [:], artistTally: [String: Tally] = [:], genreTally: [String: Tally] = [:]
        var lastPlayed: [UUID: Date] = [:], hours: [UUID: [Double]] = [:]
        for event in events where event.date <= request.now {
            guard let track = byID[event.trackID] else { continue }
            let weight = pow(0.5, request.now.timeIntervalSince(event.date) / Self.halfLife)
            func add(_ tally: inout Tally) { tally.good += event.reward * weight; tally.total += weight }
            add(&trackTally[track.id, default: Tally()])
            add(&artistTally[key(track.artist), default: Tally()])
            if let genre = track.genre { add(&genreTally[key(genre), default: Tally()]) }
            lastPlayed[track.id] = event.date
            if !event.skipped { hours[track.id, default: []].append(hour(event.date, request.calendar)) }
        }

        let session = currentSession(at: request.now)
        let enjoyed = session.filter { !$0.skipped }.suffix(5).compactMap { byID[$0.trackID] }
        let rejected = session.filter { $0.skipped && $0.heard < 0.5 }.suffix(5).compactMap { byID[$0.trackID] }
        let seeds = request.seeds.compactMap { byID[$0] }
        let nowHour = hour(request.now, request.calendar)

        var pool: [(track: Track, score: Double, reason: String)] = []
        for track in tracks where !request.exclude.contains(track.id) && !blocked.contains(track.id) {
            let genreMean = track.genre.flatMap { genreTally[key($0)] }?.mean(prior: Self.neutral, strength: 6) ?? Self.neutral
            let artistMean = artistTally[key(track.artist)]?.mean(prior: genreMean, strength: 4) ?? genreMean
            let tally = trackTally[track.id] ?? Tally()
            // What years of listening say. A song's own plays count most, then its artist, then its genre.
            let songLove = known?.songs[track.id] ?? 0, artistLove = known?.artists[track.id] ?? 0
            let love = max(songLove, 0.7 * artistLove, 0.3 * (track.genre.flatMap { known?.genres[key($0)] } ?? 0))
            var taste = tally.mean(prior: known == nil ? artistMean : 0.5 * artistMean + 0.5 * (0.3 + 0.7 * love), strength: 2)
            if known != nil { taste += (0.6 - 0.3 * request.adventure) * love }
            if liked.contains(track.id) { taste += known == nil ? 0.15 : 0.08 }

            let seedFit = seeds.map { similarity(track, $0) }.max() ?? 0
            let sessionFit = average(enjoyed.map { similarity(track, $0) })
            let dislike = rejected.map { similarity(track, $0) }.max() ?? 0

            var timeFit = 0.0
            if let played = hours[track.id], played.count >= 3 {
                timeFit = average(played.map { max(0, 1 - hourGap($0, nowHour) / 4) })
            }
            var fatigue = 0.0
            if let last = lastPlayed[track.id] {
                fatigue = exp(-request.now.timeIntervalSince(last) / (18 * 3600))
            }
            let unknown = 1 / (1 + tally.total + 8 * songLove).squareRoot()
            let explore = (request.adventure * 0.7 - 0.12) * unknown

            var score = taste + 0.35 * sessionFit - 0.4 * dislike + 0.15 * timeFit - 0.8 * fatigue + explore
            score += seeds.isEmpty ? 0 : 1.2 * seedFit
            // Clear favorites would otherwise open each mix in the same order.
            score += Double.random(in: 0...((known == nil ? 0.05 : 0.2) + 0.1 * request.adventure), using: &random)

            pool.append((track, score, reason(track, tally: tally.total, artistMean: artistMean, seeds: seeds,
                                              seedFit: seedFit, enjoyed: enjoyed, timeFit: timeFit, unknown: unknown,
                                              songLove: songLove, artistLove: artistLove)))
        }
        pool.sort { $0.score > $1.score }
        // Ordering looks at a shortlist, so weak songs never win on variety alone.
        return order(Array(pool.prefix(max(request.count * 3, 40))), count: request.count,
                     startEnergy: (enjoyed.last ?? seeds.first)?.sound?.energy)
    }

    public func picks(_ request: Request = Request()) -> [Pick] {
        var random = SystemRandomNumberGenerator()
        return picks(request, using: &random)
    }

    /// A new order for a list each time. It is chance above all, leaning a little toward songs the user loves and away
    /// from ones skipped or heard lately. Songs from the last hours come last, and an artist's songs are spread out.
    public func shuffled<G: RandomNumberGenerator>(_ ids: [UUID], now: Date = Date(), using random: inout G) -> [UUID] {
        var seen: Set<String> = [], songs: [Track] = [], unknown: [UUID] = []
        for id in ids {
            guard let track = byID[id] else { unknown.append(id); continue }
            // The same song from a single and from an album counts once.
            if seen.insert(Self.songKey(track)).inserted { songs.append(track) }
        }
        let wanted = Set(songs.map(\.id))
        var tallies: [UUID: Tally] = [:], artists: [String: Tally] = [:], last: [UUID: Date] = [:]
        for event in events where event.date <= now {
            guard let track = byID[event.trackID] else { continue }
            let weight = pow(0.5, now.timeIntervalSince(event.date) / Self.halfLife)
            artists[Self.mainArtist(track.artist), default: Tally()].good += event.reward * weight
            artists[Self.mainArtist(track.artist), default: Tally()].total += weight
            guard wanted.contains(track.id) else { continue }
            tallies[track.id, default: Tally()].good += event.reward * weight
            tallies[track.id, default: Tally()].total += weight
            last[track.id] = event.date
        }
        var early: [(track: Track, key: Double)] = [], late: [(track: Track, key: Double)] = []
        for track in songs {
            let artist = artists[Self.mainArtist(track.artist)]?.mean(prior: Self.neutral, strength: 4) ?? Self.neutral
            let taste = (tallies[track.id] ?? Tally()).mean(prior: artist, strength: 2)
            let love = max(known?.songs[track.id] ?? 0, 0.6 * (known?.artists[track.id] ?? 0))
            let age = last[track.id].map { now.timeIntervalSince($0) } ?? .infinity
            let weight = (0.4 + 0.7 * taste + 0.4 * love) * (1 - 0.85 * exp(-age / (36 * 3600)))
            // A song with twice the weight is twice as likely to be drawn next.
            let key = -log(Double.random(in: Double.ulpOfOne..<1, using: &random)) / max(weight, 0.01)
            if age < 4 * 3600 { late.append((track, key)) } else { early.append((track, key)) }
        }
        let order = early.sorted { $0.key < $1.key }.map(\.track) + late.sorted { $0.key < $1.key }.map(\.track)
        return Self.spread(order).map(\.id) + unknown.shuffled(using: &random)
    }

    public func shuffled(_ ids: [UUID]) -> [UUID] {
        var random = SystemRandomNumberGenerator()
        return shuffled(ids, using: &random)
    }

    /// Moves songs just far enough that an artist isn't heard again within the next few songs, where the list allows it.
    static func spread(_ songs: [Track]) -> [Track] {
        var left = Array(songs.reversed()), result: [Track] = [], recent: [String] = []
        let gap = min(4, Set(songs.map { mainArtist($0.artist) }).count - 1)
        while !left.isEmpty {
            let ahead = left.suffix(40).reversed()
            var back = 0
            for (offset, track) in ahead.enumerated() where !recent.contains(mainArtist(track.artist)) { back = offset; break }
            let track = left.remove(at: left.count - 1 - back)
            result.append(track)
            recent = Array((recent + [mainArtist(track.artist)]).suffix(max(gap, 0)))
        }
        return result
    }

    /// The first artist named, so "A feat. B" and "A & C" both count as A.
    public static func mainArtist(_ artist: String) -> String {
        var name = artist.lowercased()
        for mark in [" feat", " ft.", " & ", ", ", " x "] {
            if let cut = name.range(of: mark), cut.lowerBound > name.startIndex { name = String(name[..<cut.lowerBound]) }
        }
        return name
    }

    public static func songKey(_ track: Track) -> String { "\(track.title.lowercased())|\(mainArtist(track.artist))" }

    private func order(_ shortlist: [(track: Track, score: Double, reason: String)], count: Int, startEnergy: Double?) -> [Pick] {
        var left = shortlist, result: [Pick] = [], recentArtists: [String] = [], albums: [String: Int] = [:]
        var energy = startEnergy
        while result.count < count, !left.isEmpty {
            var best = 0, bestValue = -Double.infinity
            for (index, item) in left.enumerated() {
                var value = item.score
                if let gap = recentArtists.reversed().firstIndex(of: key(item.track.artist)) {
                    value -= 0.6 / Double(recentArtists.reversed().distance(from: recentArtists.reversed().startIndex, to: gap) + 1)
                }
                if !item.track.album.isEmpty { value -= 0.08 * Double(albums[key(item.track.album)] ?? 0) }
                if let energy, let next = item.track.sound?.energy { value -= 0.3 * abs(energy - next) }
                if value > bestValue { best = index; bestValue = value }
            }
            let item = left.remove(at: best)
            result.append(Pick(trackID: item.track.id, score: item.score, reason: item.reason))
            recentArtists = Array((recentArtists + [key(item.track.artist)]).suffix(5))
            albums[key(item.track.album), default: 0] += 1
            energy = item.track.sound?.energy ?? energy
        }
        return result
    }

    /// 0...1. Same artist, genre, era, shared playlists and measured sound.
    func similarity(_ a: Track, _ b: Track) -> Double {
        if a.id == b.id { return 1 }
        var score = 0.0, possible = 0.35 + 0.2
        if key(a.artist) == key(b.artist) { score += 0.35 }
        if neighbors[a.id]?.contains(b.id) == true { score += 0.2 }
        if let x = a.genre, let y = b.genre { possible += 0.25; if key(x) == key(y) { score += 0.25 } }
        if let x = a.year, let y = b.year { possible += 0.1; score += 0.1 * max(0, 1 - Double(abs(x - y)) / 15) }
        if let x = a.sound, let y = b.sound {
            possible += 0.3
            // Most songs are loosely alike, so only close matches should count.
            score += 0.3 * max(0, (x.similarity(to: y) - 0.6) / 0.4)
        }
        return score / possible
    }

    private func currentSession(at now: Date) -> [PlayEvent] {
        var session: [PlayEvent] = [], edge = now
        for event in events.reversed() where event.date <= now {
            guard edge.timeIntervalSince(event.date) < Self.sessionGap else { break }
            session.append(event)
            edge = event.date
        }
        return session.reversed()
    }

    private func reason(_ track: Track, tally: Double, artistMean: Double, seeds: [Track], seedFit: Double,
                        enjoyed: [Track], timeFit: Double, unknown: Double, songLove: Double, artistLove: Double) -> String {
        if let seed = seeds.max(by: { similarity(track, $0) < similarity(track, $1) }), seedFit > 0.3 {
            return "Similar to \(seed.title)"
        }
        if let near = enjoyed.last(where: { similarity(track, $0) > 0.45 }) { return "Goes with \(near.title)" }
        if timeFit > 0.6 { return "You play this around now" }
        if songLove > 0.5 { return "One of your most played" }
        if artistLove > 0.4 { return songLove > 0 ? "You play a lot of \(track.artist)" : "By an artist you play a lot" }
        if liked.contains(track.id) { return "From your liked songs" }
        if tally == 0 { return artistMean > 0.65 ? "New, from an artist you like" : "Not played yet" }
        if artistMean > 0.65 { return "You play a lot of \(track.artist)" }
        return unknown > 0.6 ? "Worth another listen" : "A regular of yours"
    }

    private func key(_ text: String) -> String { text.lowercased() }
    private func average(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
    private func hour(_ date: Date, _ calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
    private func hourGap(_ a: Double, _ b: Double) -> Double { min(abs(a - b), 24 - abs(a - b)) }
}

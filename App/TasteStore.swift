import Foundation
import MusicCore
import Observation

/// Keeps what the user listens to most, from stats.fm, Spotify's data file and plays in this app, and hands it to the mixes.
@MainActor @Observable
final class TasteStore {
    private struct Saved: Codable, Sendable {
        var username: String?
        var checked = Date.distantPast
        var statsFm: ListeningProfile?
        var file: ListeningProfile?
        /// Favorites Apple Music doesn't have, so they aren't searched for each time.
        var absent: Set<String> = []
    }

    enum Failure: LocalizedError {
        case badName, notFound, isPrivate, empty, busy, unreadable
        var errorDescription: String? {
            switch self {
            case .badName: "Type your stats.fm username, or paste the link to your profile."
            case .notFound: "stats.fm has no user with that name. It's the last part of your profile link."
            case .isPrivate: "Your stats.fm lists are private. Make them public in stats.fm's privacy settings, then try again."
            case .empty: "stats.fm shows no top songs for this profile. Check that they're public in its privacy settings."
            case .busy: "stats.fm isn't answering right now. Try again in a minute."
            case .unreadable: "That isn't Spotify's listening history. Pick the zip from their email, or the files named Streaming_History_Audio."
            }
        }
    }

    /// All sources together. This is what the stats screen shows.
    private(set) var profile = ListeningProfile()
    private(set) var isBusy = false
    private(set) var message: String?
    var username: String? { saved.username }
    var hasFile: Bool { saved.file != nil }
    var isConnected: Bool { saved.statsFm != nil || saved.file != nil }

    private var saved = Saved()
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let location = URL.applicationSupportDirectory.appending(path: "taste.json")
    private static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uitest") }

    init(library: Library) {
        self.library = library
        if Self.isUITest {
            if !ProcessInfo.processInfo.arguments.contains("-empty") { saved.file = Self.sample(library); profile = saved.file! }
            return
        }
        if let data = try? Data(contentsOf: location), let kept = try? JSONDecoder().decode(Saved.self, from: data) { saved = kept }
    }

    // MARK: Sources

    func connect(_ text: String) async {
        guard let name = StatsFm.username(in: text) else { message = Failure.badName.localizedDescription; return }
        await work { [self] in
            saved.statsFm = try await Self.fetch(name)
            saved.username = name
            saved.checked = Date()
        }
    }

    /// stats.fm keeps counting, so a connected profile is read again twice a day.
    func refreshIfNeeded(now: Bool = false) async {
        guard !Self.isUITest, let name = saved.username, Date().timeIntervalSince(saved.checked) > (now ? 60 : 12 * 3600) else { return }
        await work { [self] in
            saved.statsFm = try await Self.fetch(name)
            saved.checked = Date()
        }
    }

    func addFiles(_ urls: [URL]) async {
        await work { [self] in
            saved.file = try await Task.detached(priority: .userInitiated) {
                var files: [Data] = []
                for url in urls {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) { files.append(data) }
                }
                guard let listens = try? SpotifyDataFile.listens(in: files, inflate: { try (($0 as NSData).decompressed(using: .zlib)) as Data })
                else { throw Failure.unreadable }
                return ListeningProfile(listens: listens)
            }.value
        }
    }

    func disconnect() {
        saved = Saved()
        message = nil
        store()
        Task { await refreshTaste() }
    }

    private func work(_ load: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        message = nil
        defer { isBusy = false }
        do {
            try await load()
            store()
            await refreshTaste()
            DiagnosticLog.note("taste: \(ListeningProfile.Range.allCases.map { "\(profile[$0].songs.count) songs, \(profile[$0].plays) plays" })")
            await findFavorites()
        } catch {
            message = error is URLError ? "Couldn't connect. Check your internet and try again." : error.localizedDescription
            DiagnosticLog.failed("listening history", error)
        }
    }

    // MARK: Using it

    /// Adds up all sources and gives the result to the mixes. Off the main thread, as it goes through thousands of songs.
    func refreshTaste() async {
        let live = saved.statsFm, file = saved.file, tracks = library.allTracks, events = library.events
        guard live != nil || file != nil || events.count > 30 else { profile = ListeningProfile(); library.taste = nil; return }
        let (sum, taste) = await Task.detached(priority: .userInitiated) {
            let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let own = events.compactMap { event in
                byID[event.trackID].map { ImportedListen(song: .init(title: $0.title, artist: $0.artist, album: $0.album), date: event.date,
                                                         secondsPlayed: event.heard * $0.duration, skipped: event.skipped) }
            }
            let sum = ListeningProfile.joined(live: live, file: file).adding(ListeningProfile(listens: own, now: Date()))
            return (sum, Taste(profile: sum, tracks: tracks))
        }.value
        profile = sum
        library.taste = taste
    }

    /// Favorites that were never saved on Spotify aren't in the library yet. Finding them lets the mixes play them.
    /// They stay out of the library's lists until the user adds them.
    private func findFavorites() async {
        guard !Self.isUITest, let taste = library.taste else { return }
        var missing = profile.favorites(800).filter { taste.trackID(of: $0) == nil && !saved.absent.contains($0.key) }
        guard !missing.isEmpty else { return }
        let wanted = missing.count
        var found = 0
        // stats.fm knows Apple's number for most songs, which is far faster than a search for each.
        if let known = try? await AppleMusic.tracks(appleIDs: missing.compactMap(\.appleID)) {
            missing.removeAll { song in
                guard let track = song.appleID.flatMap({ known[$0] }), SongMatcher(tracks: [track]).match(song.reference) != nil else { return false }
                library.add(track)
                found += 1
                return true
            }
            if found > 0 { await refreshTaste() }
        }
        for start in stride(from: 0, to: missing.count, by: 4) {
            let group = Array(missing[start..<min(start + 4, missing.count)])
            do {
                let answers = try await withThrowingTaskGroup(of: (String, Track?).self) { tasks in
                    for song in group { tasks.addTask { (song.key, try await AppleMusic.find(song.reference)) } }
                    return try await tasks.reduce(into: []) { $0.append($1) }
                }
                for (key, track) in answers {
                    if let track { library.add(track); found += 1 } else { saved.absent.insert(key) }
                }
            } catch {
                // The rest is looked up the next time stats.fm is read.
                DiagnosticLog.note("favorites, \(start) of \(missing.count) looked up: \(DiagnosticLog.describe(error))")
                break
            }
        }
        store()
        DiagnosticLog.note("favorites: \(found) of \(wanted) found")
        if found > 0 { await refreshTaste() }
    }

    func track(for song: ListeningProfile.Song) -> Track? { library.taste?.trackID(of: song).flatMap { library.byID[$0] } }

    private func store() {
        guard !Self.isUITest, let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: location, options: .atomic)
    }

    // MARK: stats.fm

    private nonisolated static func fetch(_ name: String) async throws -> ListeningProfile {
        var profile = ListeningProfile()
        for range in ListeningProfile.Range.allCases {
            var period = ListeningProfile.Period()
            let songs = try await rows("top/tracks", name, range, pages: range == .month ? 2 : range == .halfYear ? 5 : 10) { try StatsFm.songs($0, range) } key: { $0.key }
            let artists = try await rows("top/artists", name, range, pages: 2) { try StatsFm.artists($0, range) } key: { $0.name }
            // The site sorts by time listened. Plays are what the lists here show.
            period.songs = songs.map(\.item).sorted { $0.plays > $1.plays }
            period.artists = artists.map(\.item).sorted { $0.plays > $1.plays }
            period.isRankOnly = !songs.contains(where: \.hasCount)
            // The totals are a bonus. The lists work without them.
            if let totals = try? await StatsFm.totals(ask("streams/stats", name, range)) { (period.plays, period.seconds) = totals }
            profile[range] = period
        }
        guard !profile.isEmpty else { throw Failure.empty }
        return profile
    }

    private nonisolated static func rows<Item>(_ path: String, _ name: String, _ range: ListeningProfile.Range, pages: Int,
                                               read: (Data) throws -> [StatsFm.Row<Item>], key: (Item) -> String) async throws -> [StatsFm.Row<Item>] {
        var all: [StatsFm.Row<Item>] = [], seen = Set<String>()
        for page in 0..<pages {
            let rows: [StatsFm.Row<Item>]
            do { rows = try read(await ask(path, name, range, offset: page * 100)) } catch where page > 0 { break }
            // Stops at the end of the list, also if the site ignores where to start.
            let new = rows.filter { seen.insert(key($0.item)).inserted }
            all += new
            if new.isEmpty || rows.count < 100 { break }
        }
        return all
    }

    private nonisolated static func ask(_ path: String, _ name: String, _ range: ListeningProfile.Range, offset: Int = 0) async throws -> Data {
        var characters = CharacterSet.alphanumerics
        characters.insert(charactersIn: "-._~")
        let user = name.addingPercentEncoding(withAllowedCharacters: characters) ?? name
        var request = URLRequest(url: URL(string: "https://api.stats.fm/api/v1/users/\(user)/\(path)?range=\(StatsFm.range(range))&limit=100&offset=\(offset)")!, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for attempt in 0..<3 {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200..<300: return data
            case 401, 403: throw Failure.isPrivate
            case 404: throw String(decoding: data, as: UTF8.self).lowercased().contains("private") ? Failure.isPrivate : Failure.notFound
            default: if attempt < 2 { try await Task.sleep(for: .seconds(2 * (attempt + 1))) }
            }
        }
        throw Failure.busy
    }

    private static func sample(_ library: Library) -> ListeningProfile {
        let now = Date()
        return ListeningProfile(listens: library.tracks.enumerated().flatMap { index, track in
            (0..<(60 / (index + 1))).map { ImportedListen(song: .init(title: track.title, artist: track.artist, album: track.album),
                                                          date: now.addingTimeInterval(-Double($0) * 200_000), secondsPlayed: 200, skipped: false) }
        })
    }
}

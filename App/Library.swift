import AVFoundation
import MusicCore
import Observation

/// Everything the user has: songs, playlists and listening history. Saved as one file on the phone.
@MainActor @Observable
final class Library {
    private struct Saved: Codable, Sendable {
        var tracks: [Track] = []
        var playlists: [Playlist] = []
        var events: [PlayEvent] = []
        var blocked: Set<UUID> = []
        /// Optional because the first release saved files without it.
        var hidden: Set<String>?
        /// Apple's numbers of songs whose album was checked, so each is asked about once.
        var settled: Set<String>?
    }

    private var saved = Saved()
    private(set) var byID: [UUID: Track] = [:]
    /// Apart from the rest, so noting a play doesn't redraw every screen that shows songs or playlists.
    private(set) var events: [PlayEvent] = []
    /// What the user plays most, worked out by `TasteStore`.
    var taste: Taste?
    /// Set when the library file exists but can't be read, so it is never overwritten.
    private(set) var loadError: String?

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private var file: URL { folder.appending(path: "library.json") }
    private var songsFolder: URL { folder.appending(path: "Songs") }

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: songsFolder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            do { saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file)) }
            catch { loadError = error.localizedDescription }
        }
        events = saved.events
        saved.events = []
        // The app's folder moves with each update, so covers kept on the phone are found again by name.
        for index in saved.tracks.indices {
            if let art = saved.tracks[index].artworkURL, art.isFileURL {
                saved.tracks[index].artworkURL = songsFolder.appending(path: art.lastPathComponent)
            }
        }
        byID = Dictionary(saved.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if loadError == nil, likedList == nil { saved.playlists.insert(Playlist(name: "Liked Songs", isLikedSongs: true), at: 0) }
        joinLikedSongs()
    }

    var allTracks: [Track] { saved.tracks }
    var tracks: [Track] {
        // Comparing with the same array is instant, so this only filters again after a change.
        let all = saved.tracks
        if let kept = inLibraryCache, kept.all == all { return kept.result }
        let result = all.filter(\.inLibrary)
        inLibraryCache = (all, result)
        return result
    }
    @ObservationIgnored private var inLibraryCache: (all: [Track], result: [Track])?
    @ObservationIgnored private var albumCache: (all: [Track], result: [Group])?
    @ObservationIgnored private var artistCache: (all: [Track], result: [Group])?
    @ObservationIgnored private var knownCache: (all: [Track], result: (appleIDs: [String: UUID], songs: Set<String>))?
    @ObservationIgnored private var savedByCache: (artist: String, all: [Track], lists: [Playlist], result: [SavedSong])?
    @ObservationIgnored private var mainArtists: [String: String] = [:]
    @ObservationIgnored private var likedCache: (lists: [Playlist], ids: Set<UUID>)?
    @ObservationIgnored private let writer = Writer()
    var playlists: [Playlist] { saved.playlists }
    /// Liked songs from Spotify belong in the one Liked Songs list. Login imports stay apart, because they must be removable.
    func joinLikedSongs() {
        guard let home = saved.playlists.firstIndex(where: { $0.isLikedSongs && $0.origin == .local }) else { return }
        for list in saved.playlists where list.isLikedSongs && list.origin == .spotifyFile {
            saved.playlists[home].merge(list.entries)
        }
        saved.playlists.removeAll { $0.isLikedSongs && $0.origin == .spotifyFile }
    }

    private var likedList: Playlist? { saved.playlists.first { $0.isLikedSongs && $0.origin == .local } }

    func url(for track: Track) -> URL? { track.localFile.map { songsFolder.appending(path: $0) } }

    // MARK: Songs

    /// Adds a song, or updates the copy already here. Returns the stored version.
    @discardableResult
    func add(_ track: Track) -> Track {
        if let appleID = track.appleID, let index = saved.tracks.firstIndex(where: { $0.appleID == appleID }) {
            if track.inLibrary, !saved.tracks[index].inLibrary { update(saved.tracks[index].id) { $0.inLibrary = true; $0.addedAt = Date() } }
            return saved.tracks[index]
        }
        saved.tracks.append(track)
        byID[track.id] = track
        save()
        return track
    }

    /// Songs that are only being looked at aren't stored. This stores one the moment something is done with it.
    @discardableResult
    func kept(_ track: Track) -> Track { byID[track.id] ?? add(track) }

    /// The copy already here of a song Apple Music showed, if there is one.
    func stored(_ track: Track) -> Track { byID[track.id] ?? track.appleID.flatMap { known.appleIDs[$0] }.flatMap { byID[$0] } ?? track }

    /// Whether the song is in the library, also when it came from another album.
    func has(_ track: Track) -> Bool { track.inLibrary || known.songs.contains(Recommender.songKey(track)) }

    func save(_ track: Track) {
        update(kept(track).id) { if !$0.inLibrary { $0.inLibrary = true; $0.addedAt = Date() } }
    }

    private var known: (appleIDs: [String: UUID], songs: Set<String>) {
        let all = saved.tracks
        if let cache = knownCache, cache.all == all { return cache.result }
        let result = (Dictionary(all.compactMap { track in track.appleID.map { ($0, track.id) } }, uniquingKeysWith: { a, _ in a }),
                      Set(all.filter(\.inLibrary).map(Recommender.songKey)))
        knownCache = (all, result)
        return result
    }

    /// The user's songs by one artist, with the playlists each is in.
    func saved(by artist: String) -> [SavedSong] {
        let all = saved.tracks, lists = saved.playlists
        if let cache = savedByCache, cache.artist == artist, cache.all == all, cache.lists == lists { return cache.result }
        let result = SavedSong.by(artist, tracks: all, playlists: lists)
        savedByCache = (artist, all, lists, result)
        return result
    }

    func update(_ id: UUID, _ change: (inout Track) -> Void) {
        guard let index = saved.tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&saved.tracks[index])
        byID[id] = saved.tracks[index]
        save()
    }

    func remove(_ track: Track) {
        hide(AppleLibrarySync.songKey(track))
        for url in [url(for: track), track.artworkURL].compactMap({ $0 }) where url.isFileURL { try? FileManager.default.removeItem(at: url) }
        saved.tracks.removeAll { $0.id == track.id }
        byID[track.id] = nil
        for index in saved.playlists.indices {
            for entry in saved.playlists[index].entries.indices where saved.playlists[index].entries[entry].trackID == track.id {
                saved.playlists[index].entries[entry].trackID = nil
            }
        }
        save()
    }

    private func hide(_ key: String?) { if let key { saved.hidden = (saved.hidden ?? []).union([key]) } }

    func mergeAppleLibrary(songs: [Track], playlists: [ApplePlaylist]) {
        var sync = AppleLibrarySync(tracks: saved.tracks, playlists: saved.playlists, hidden: saved.hidden ?? [])
        sync.merge(songs: songs, playlists: playlists)
        saved.tracks = sync.tracks
        saved.playlists = sync.playlists
        byID = Dictionary(saved.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        rematchMissing()
    }

    /// Fills in covers, genres and quality that the Apple Music library leaves out.
    func addDetails(_ details: [UUID: Track]) {
        for index in saved.tracks.indices {
            guard let detail = details[saved.tracks[index].id] else { continue }
            saved.tracks[index].artworkURL = saved.tracks[index].artworkURL ?? detail.artworkURL
            saved.tracks[index].appleID = saved.tracks[index].appleID ?? detail.appleID
            saved.tracks[index].genre = detail.genre ?? saved.tracks[index].genre
            saved.tracks[index].year = saved.tracks[index].year ?? detail.year
            saved.tracks[index].quality = detail.quality ?? saved.tracks[index].quality
            if saved.tracks[index].duration == 0 { saved.tracks[index].duration = detail.duration }
            byID[saved.tracks[index].id] = saved.tracks[index]
        }
        save()
    }

    /// Songs not yet checked for being on a compilation rather than the artist's own album.
    var unsettled: [Track] { saved.tracks.filter(isUnsettled) }
    func isUnsettled(_ track: Track) -> Bool { track.appleID.map { saved.settled?.contains($0) != true } ?? false }

    /// The album an imported song was on.
    func importedAlbum(of id: UUID) -> String? {
        for list in saved.playlists where list.origin != .appleMusic {
            if let entry = list.entries.first(where: { $0.trackID == id && $0.addedHere != true && !$0.reference.album.isEmpty }) { return entry.reference.album }
        }
        return nil
    }

    /// Moves songs to the album they belong on. They stay the same songs, so playlists, likes and history are untouched.
    func settle(_ checked: [Track], moves: [UUID: Track]) {
        for index in saved.tracks.indices {
            guard let home = moves[saved.tracks[index].id] else { continue }
            saved.tracks[index].appleID = home.appleID
            saved.tracks[index].album = home.album
            saved.tracks[index].artworkURL = home.artworkURL ?? saved.tracks[index].artworkURL
            saved.tracks[index].year = home.year ?? saved.tracks[index].year
            saved.tracks[index].trackNumber = home.trackNumber
            saved.tracks[index].quality = home.quality ?? saved.tracks[index].quality
            saved.tracks[index].duration = home.duration > 0 ? home.duration : saved.tracks[index].duration
            byID[saved.tracks[index].id] = saved.tracks[index]
        }
        saved.settled = (saved.settled ?? []).union(checked.compactMap(\.appleID)).union(moves.values.compactMap(\.appleID))
        save()
    }

    /// Marks which Apple Music songs are downloaded, given the downloaded copies' library ids by song.
    /// Loops once, so it stays fast with big libraries.
    func setAppleDownloads(_ libraryID: (Track) -> String?) {
        for index in saved.tracks.indices {
            let found = libraryID(saved.tracks[index])
            let downloaded = found != nil
            guard saved.tracks[index].isAppleDownload != downloaded else { continue }
            saved.tracks[index].libraryID = saved.tracks[index].libraryID ?? found
            saved.tracks[index].isAppleDownload = downloaded
            byID[saved.tracks[index].id] = saved.tracks[index]
        }
        save()
    }

    /// Copies audio files in without re-encoding, so lossless stays lossless.
    func addFile(at source: URL) async throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let name = UUID().uuidString + "." + source.pathExtension.lowercased()
        let target = songsFolder.appending(path: name)
        let fallback = source.deletingPathExtension().lastPathComponent
        try await Task.detached {
            // Files in Google Drive or iCloud may still need to be fetched. The coordinator waits for that.
            var problem: NSError?, copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, error: &problem) { url in
                do { try FileManager.default.copyItem(at: url, to: target) } catch { copyError = error }
            }
            if let error = problem ?? copyError { throw error }
        }.value
        do { add(try await FileReader.track(at: target, name: name, fallbackTitle: fallback)) }
        catch { try? FileManager.default.removeItem(at: target); throw error }
        rematchMissing()
    }

    /// Measures how local files sound, for the recommender. Apple Music does not give apps its audio.
    func measureSound() async {
        for track in saved.tracks where track.sound == nil {
            guard let url = url(for: track) else { continue }
            if let sound = await Task.detached(priority: .background, operation: { FileReader.sound(at: url) }).value {
                update(track.id) { $0.sound = sound }
            }
        }
    }

    // MARK: Playlists

    func markNotFound(_ reference: SongReference) {
        for list in saved.playlists.indices {
            for entry in saved.playlists[list].entries.indices where saved.playlists[list].entries[entry].trackID == nil && saved.playlists[list].entries[entry].reference == reference {
                saved.playlists[list].entries[entry].notFound = true
            }
        }
        save()
    }

    /// A new import asks about songs again, since Apple Music keeps adding music.
    func clearNotFound() {
        for list in saved.playlists.indices {
            for entry in saved.playlists[list].entries.indices { saved.playlists[list].entries[entry].notFound = nil }
        }
        save()
    }

    func isLiked(_ id: UUID) -> Bool {
        let lists = saved.playlists
        if let kept = likedCache, kept.lists == lists { return kept.ids.contains(id) }
        let ids = Set(lists.filter(\.isLikedSongs).flatMap { $0.entries.compactMap(\.trackID) })
        likedCache = (lists, ids)
        return ids.contains(id)
    }

    func toggleLike(_ track: Track) {
        if isLiked(track.id) {
            hide(AppleLibrarySync.likeKey(track))
            for index in saved.playlists.indices where saved.playlists[index].isLikedSongs {
                saved.playlists[index].entries.removeAll { $0.trackID == track.id }
            }
        } else if let list = likedList {
            if let key = AppleLibrarySync.likeKey(track) { saved.hidden?.remove(key) }
            update(track.id) { $0.inLibrary = true }
            append(track, to: list.id)
        }
        save()
    }

    @discardableResult
    func addPlaylist(_ playlist: Playlist) -> Playlist {
        saved.playlists.append(playlist)
        save()
        return playlist
    }

    func playlist(_ id: UUID) -> Playlist? { saved.playlists.first { $0.id == id } }

    func append(_ track: Track, to playlistID: UUID) {
        updatePlaylist(playlistID) {
            $0.entries.append(PlaylistEntry(trackID: track.id, reference: SongReference(title: track.title, artist: track.artist,
                                                                                       album: track.album, duration: track.duration), addedHere: true))
        }
    }

    func updatePlaylist(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let index = saved.playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&saved.playlists[index])
        save()
    }

    func removePlaylist(_ id: UUID) {
        hide(playlist(id)?.appleID.map(AppleLibrarySync.playlistKey))
        saved.playlists.removeAll { $0.id == id }
        save()
    }

    func removeSpotifyLoginData() { saved.playlists.removeAll { $0.origin == .spotifyLogin }; save() }

    func tracks(in playlist: Playlist) -> [Track] { playlist.entries.compactMap { $0.trackID.flatMap { byID[$0] } } }

    /// Fills gaps in playlists with songs that are now in the library.
    func rematchMissing() {
        let matcher = SongMatcher(tracks: tracks)
        for list in saved.playlists.indices {
            for entry in saved.playlists[list].entries.indices where saved.playlists[list].entries[entry].trackID == nil {
                saved.playlists[list].entries[entry].trackID = matcher.match(saved.playlists[list].entries[entry].reference)?.id
            }
        }
        save()
    }

    // MARK: Listening

    func log(_ event: PlayEvent) { events.append(event); save() }

    func block(_ track: Track) { saved.blocked.insert(track.id); save() }
    func resetTaste() { events = []; saved.blocked = []; save() }

    /// What the recommender works from. A copy, so the work can happen away from the screen.
    struct Listening: Sendable {
        var tracks: [Track]
        var events: [PlayEvent]
        var playlists: [Playlist]
        var blocked: Set<UUID>
        var taste: Taste?

        var recommender: Recommender { Recommender(tracks: tracks, events: events, playlists: playlists, blocked: blocked, taste: taste) }

        /// Songs the user may not have yet, best fit first.
        func ranked(_ songs: [Track], near seeds: [UUID]) -> [Track] {
            let ids = Set(songs.map(\.id)), byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let all = tracks.filter { !ids.contains($0.id) }
            return Recommender(tracks: all + songs, events: events, playlists: playlists, blocked: blocked, taste: taste)
                .picks(.init(count: songs.count, adventure: 0.6, seeds: seeds, exclude: Set(all.map(\.id)))).compactMap { byID[$0.trackID] }
        }
    }

    var listening: Listening { Listening(tracks: saved.tracks, events: events, playlists: saved.playlists, blocked: saved.blocked, taste: taste) }
    var recommender: Recommender { listening.recommender }

    /// A new order for these songs. Playlists play no part in it, and leaving them out makes it quick.
    func shuffled(_ ids: [UUID]) -> [UUID] {
        Recommender(tracks: saved.tracks, events: events, playlists: [], blocked: saved.blocked, taste: taste).shuffled(ids)
    }

    // MARK: Browsing

    /// An artist or an album, made from the songs in the library.
    struct Group: Identifiable, Hashable {
        enum Kind: Hashable { case artist, album }
        let kind: Kind
        let name: String
        let artist: String
        let tracks: [Track]
        var id: String { "\(kind)|\(name)|\(artist)".lowercased() }
        static func == (a: Group, b: Group) -> Bool { a.id == b.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    var albums: [Group] {
        let all = tracks
        if let kept = albumCache, kept.all == all { return kept.result }
        let result = makeAlbums()
        albumCache = (all, result)
        return result
    }

    var artists: [Group] {
        let all = tracks
        if let kept = artistCache, kept.all == all { return kept.result }
        let result = makeArtists()
        artistCache = (all, result)
        return result
    }

    private func makeAlbums() -> [Group] {
        Dictionary(grouping: tracks.filter { !$0.album.isEmpty }) { "\($0.album)|\(mainArtist($0))".lowercased() }.values
            .map { Group(kind: .album, name: $0[0].album, artist: mainArtist($0[0]), tracks: $0.sorted { ($0.trackNumber ?? 999, $0.title) < ($1.trackNumber ?? 999, $1.title) }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func makeArtists() -> [Group] {
        Dictionary(grouping: tracks) { mainArtist($0).lowercased() }.values
            .map { Group(kind: .artist, name: mainArtist($0[0]), artist: "", tracks: $0.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "A feat. B" and "A, B" are both filed under A.
    func mainArtist(_ track: Track) -> String {
        if let known = mainArtists[track.artist] { return known }
        // The comma in "Tyler, The Creator" is part of the name.
        let name = track.artist.replacingOccurrences(of: #", (?!The ).*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?)\s.*$"#, with: "", options: .regularExpression)
        mainArtists[track.artist] = name
        return name
    }

    /// The artists the user listens to most, each with one of their songs on Apple Music. Likes and full plays count, skips count against.
    func topArtists(_ limit: Int) -> [(name: String, songID: String)] {
        var score: [String: Double] = [:], song: [String: String] = [:]
        for track in tracks {
            let name = mainArtist(track)
            score[name, default: 0] += isLiked(track.id) ? 2 : 1
            if let id = track.appleID { song[name] = id }
        }
        for event in events.suffix(3000) {
            guard let track = byID[event.trackID] else { continue }
            let name = mainArtist(track)
            score[name, default: 0] += event.skipped ? -1 : 3
            if song[name] == nil { song[name] = track.appleID }
        }
        // Years of listening say more than how many songs were saved.
        if let taste {
            for (id, love) in taste.artists where love > 0.1 {
                guard let track = byID[id], let appleID = track.appleID else { continue }
                let name = mainArtist(track)
                score[name] = max(score[name] ?? 0, 400 * love)
                song[name] = song[name] ?? appleID
            }
        }
        return score.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .compactMap { artist in song[artist.key].map { (artist.key, $0) } }.prefix(limit).map { $0 }
    }

    /// Songs played lately, newest first, each once.
    var recentTracks: [Track] {
        var seen = Set<UUID>()
        return events.suffix(300).sorted { $0.date > $1.date }.filter { !$0.skipped && seen.insert($0.trackID).inserted }
            .prefix(12).compactMap { byID[$0.trackID] }
    }

    var topGenres: [String] {
        Dictionary(grouping: tracks.compactMap(\.genre), by: { $0 }).filter { $0.value.count > 1 }
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(8).map(\.key)
    }

    // MARK: Saving

    private var whole: Saved { var all = saved; all.events = events; return all }

    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, loadError == nil else { return }
            // A big library takes a moment to write, which would make scrolling stutter if it happened here.
            let copy = whole, target = file, writer = writer, turn = writer.nextTurn()
            await Task.detached(priority: .utility) { writer.write(copy, to: target, turn: turn) }.value
        }
    }

    func saveNow() {
        guard loadError == nil else { return }
        writer.write(whole, to: file, turn: writer.nextTurn())
    }

    /// Writes one save at a time, and never an older one over a newer one.
    private final class Writer: @unchecked Sendable {
        private let lock = NSLock()
        private var issued = 0, written = 0

        func nextTurn() -> Int {
            lock.withLock { issued += 1; return issued }
        }

        func write(_ content: Saved, to file: URL, turn: Int) {
            guard let data = try? JSONEncoder().encode(content) else { return }
            lock.withLock {
                guard turn > written else { return }
                if (try? data.write(to: file, options: .atomic)) != nil { written = turn }
            }
        }
    }

    func loadSample() {
        let rows = [("Night Drive", "The Lanterns", "Neon Roads", "Synthwave", 2019), ("Paper Boats", "Mira Vale", "Low Tide", "Indie", 2021),
                    ("Gold Teeth", "Kaito Reyes", "Heavy Weather", "Hip-Hop", 2023), ("Slow Orbit", "Mira Vale", "Low Tide", "Indie", 2021),
                    ("Afterglow", "Juniper Lane", "Afterglow", "Pop", 2024), ("Static Bloom", "The Lanterns", "Neon Roads", "Synthwave", 2019),
                    ("Corner Store", "Kaito Reyes", "Heavy Weather", "Hip-Hop", 2023), ("Blue Hour", "Odette Finch", "Blue Hour", "Jazz", 2016)]
        var ids: [Track] = []
        for (title, artist, album, genre, year) in rows {
            ids.append(add(Track(title: title, artist: artist, album: album, genre: genre, year: year, duration: 214, appleID: title)))
        }
        toggleLike(ids[0]); toggleLike(ids[4])
        for track in ids.prefix(4) { log(PlayEvent(trackID: track.id, date: Date(timeIntervalSinceNow: -90_000), heard: 1, skipped: false)) }
        let list = addPlaylist(Playlist(name: "Late Drives", origin: .spotifyFile))
        for track in ids.prefix(5) { append(track, to: list.id) }
        updatePlaylist(list.id) { $0.entries.append(PlaylistEntry(reference: SongReference(title: "Missing One", artist: "Nobody")))
            $0.entries[$0.entries.count - 1].notFound = true }
    }
}

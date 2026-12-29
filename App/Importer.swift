import Foundation
import MusicCore
import Observation

/// Brings playlists in and finds each song on Apple Music. Can be stopped and picked up again later.
@MainActor @Observable
final class Importer {
    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var message: String?

    /// True while imported songs still wait to be looked up. It survives a restart, so the app can carry on by itself.
    private(set) var isUnfinished: Bool {
        didSet { UserDefaults.standard.set(isUnfinished, forKey: "unfinishedImport") }
    }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var albumTask: Task<Void, Never>?

    private(set) var isSyncing = false
    @ObservationIgnored private var lastSync = Date.distantPast
    private(set) var isLinked = UserDefaults.standard.bool(forKey: "appleLibrary")

    init(library: Library) {
        self.library = library
        // Imports from before this was saved count as unfinished if songs are missing.
        isUnfinished = UserDefaults.standard.object(forKey: "unfinishedImport") as? Bool
            ?? library.playlists.contains { !$0.missing.isEmpty }
    }

    /// Brings in the user's Apple Music library. After the first time it repeats by itself when the app opens.
    func syncAppleMusic() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        message = nil
        do {
            let found = try await AppleMusic.userLibrary()
            library.mergeAppleLibrary(songs: found.songs, playlists: found.playlists)
            isLinked = true
            UserDefaults.standard.set(true, forKey: "appleLibrary")
            lastSync = Date()
            message = found.songs.isEmpty && found.playlists.isEmpty
                ? "Your Apple Music library is empty on this phone. Turn on Sync Library in Settings, Apps, Music, then try again."
                : "Your Apple Music library is here. New songs and playlists show up on their own."
        } catch { message = AppleMusic.explain(error); return }
        await AppleMusic.refreshDownloads(in: library)
        Task { await addDetails(); fixAlbums() }
    }

    func syncIfNeeded() async {
        guard isLinked, Date().timeIntervalSince(lastSync) > 300 else { return }
        let shown = message
        await syncAppleMusic()
        message = shown
    }

    private func addDetails() async {
        let bare = library.tracks.filter { $0.artworkURL == nil && $0.localFile == nil && $0.isOnAppleMusic }
        let known = bare.filter { $0.appleID != nil }
        for start in stride(from: 0, to: known.count, by: 100) {
            guard let details = try? await AppleMusic.details(for: Array(known[start..<min(start + 100, known.count)])) else { return }
            library.addDetails(details)
        }
        // A few hundred per launch keeps Apple from slowing the app down.
        for track in bare.filter({ $0.appleID == nil }).prefix(300) {
            let reference = SongReference(title: track.title, artist: track.artist, album: track.album, duration: track.duration)
            guard let match = try? await AppleMusic.find(reference) else { continue }
            library.addDetails([track.id: match])
        }
    }

    /// Returns the files that hold listening history, which the taste keeps.
    func addSpotifyFiles(_ urls: [URL]) -> [URL] {
        var lists = 0, unreadable = 0, history: [URL] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let content = try? SpotifyDataFile.read(data) else { unreadable += 1; continue }
            switch content {
            case .playlists(let found): add(found, origin: .spotifyFile); lists += found.count
            case .history: history.append(url)
            }
        }
        guard lists > 0 else {
            if history.isEmpty { message = "No playlists found. Pick the files named Playlist1.json and YourLibrary.json." }
            return history
        }
        if unreadable > 0 { message = "Skipped \(unreadable) files that hold no music." }
        findSongs()
        return history
    }

    func add(_ imported: [ImportedPlaylist], origin: Playlist.Origin) {
        for list in imported {
            let entries = list.songs.map { PlaylistEntry(reference: $0) }
            // Importing again refreshes a playlist and keeps the songs already found.
            if let old = library.playlists.first(where: { $0.name == list.name && $0.origin == origin }) {
                let known = Dictionary(old.entries.map { ($0.reference, $0) }, uniquingKeysWith: { a, _ in a })
                library.updatePlaylist(old.id) { $0.entries = entries.map { known[$0.reference] ?? $0 } }
            } else {
                library.addPlaylist(Playlist(name: list.name, origin: origin, isLikedSongs: list.isLikedSongs, entries: entries))
            }
        }
        library.joinLikedSongs()
        library.clearNotFound()
        DiagnosticLog.note("imported \(imported.count) lists, songs in each: \(imported.map(\.songs.count).prefix(60))")
    }

    /// Logs in if needed, then brings in every playlist and the liked songs.
    func importFromSpotify(_ spotify: SpotifyLogin) async {
        message = nil
        do {
            let lists = try await spotify.fetchPlaylists()
            add(lists, origin: .spotifyLogin)
            findSongs()
        } catch SpotifyLogin.Failure.cancelled {} catch { message = error.localizedDescription }
    }

    func findSongs() {
        guard !isRunning else { return }
        isRunning = true
        isUnfinished = true
        message = nil
        task = Task {
            await run()
            isRunning = false
            fixAlbums()
        }
    }

    /// Picks up an import that stopped before every song was looked up.
    func continueIfNeeded() { if isUnfinished { findSongs() } }

    func stop() { task?.cancel() }

    private func fail(_ error: Error) {
        message = error is CancellationError
            ? "Stopped. You can pick this up again any time."
            : "Your playlists are saved, but their songs couldn't be looked up. " + AppleMusic.explain(error)
        if !(error is CancellationError) { DiagnosticLog.failed("song lookup, \(done) of \(total) done", error) }
    }

    private func run() async {
        library.rematchMissing()
        var seen = Set<SongReference>()
        var wanted = library.playlists.flatMap(\.missing).filter { $0.notFound != true }.map(\.reference).filter { seen.insert($0).inserted }
        done = 0
        total = wanted.count
        var missed = 0

        // Most songs carry an exact code, which is fast. Only the rest need a search each.
        let coded = wanted.filter { $0.isrc != nil }
        var matched = Set<SongReference>()
        for start in stride(from: 0, to: coded.count, by: 25) {
            if Task.isCancelled { message = "Stopped. You can pick this up again any time."; return }
            let group = Array(coded[start..<min(start + 25, coded.count)])
            let found: [String: [SongCopy]]
            do { found = try await retrying { try await AppleMusic.find(isrcs: group.compactMap(\.isrc)) } }
            catch where AppleMusic.isRefusal(error) || error is CancellationError { fail(error); return }
            catch { break } // The search below still finds these.
            for reference in group {
                guard let options = found[reference.isrc ?? ""], let best = (SongCopy.best(options, for: reference) ?? options.max { $0.home < $1.home })?.track else { continue }
                link(reference, to: library.add(best).id)
                matched.insert(reference)
                done += 1
            }
        }
        wanted.removeAll(where: matched.contains)

        for start in stride(from: 0, to: wanted.count, by: 4) {
            if Task.isCancelled { message = "Stopped. You can pick this up again any time."; return }
            let group = Array(wanted[start..<min(start + 4, wanted.count)])
            do {
                let found = try await findGroup(group)
                for (reference, track) in found {
                    guard let track else { missed += 1; library.markNotFound(reference); continue }
                    var saved = track
                    saved.inLibrary = true
                    let stored = library.add(saved)
                    link(reference, to: stored.id)
                }
            } catch {
                fail(error)
                return
            }
            done += group.count
        }
        isUnfinished = false
        DiagnosticLog.note("looked up \(total) songs, \(missed) not found")
        message = missed == 0 ? "All songs found." : "\(missed) songs weren't found on Apple Music. They're marked in your playlists."
    }

    // MARK: Albums

    /// Moves songs that were matched to a compilation to the artist's own album. Each song is checked once, a part of the
    /// library at a time, and it picks up where it stopped.
    func fixAlbums() {
        guard albumTask == nil, !isRunning, AppleMusic.isAllowed else { return }
        albumTask = Task {
            defer { albumTask = nil }
            // Songs in the library first, then the ones only heard.
            let waiting = library.unsettled.sorted { $0.inLibrary && !$1.inLibrary }
            guard !waiting.isEmpty else { return }
            var checked = 0, moved = 0, done: [Track] = [], moves: [UUID: Track] = [:]
            // Each change to the library redraws the screens, so changes go in together.
            @MainActor func apply() {
                guard !done.isEmpty else { return }
                library.settle(done, moves: moves)
                moved += moves.count
                done = []
                moves = [:]
            }
            do {
                for start in stride(from: 0, to: waiting.count, by: 25) {
                    let group = Array(waiting[start..<min(start + 25, waiting.count)])
                    moves.merge(try await retrying { try await self.ownAlbums(for: group) }) { _, new in new }
                    done += group
                    checked += group.count
                    if done.count >= 200 { apply() }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch { DiagnosticLog.note("albums: \(DiagnosticLog.describe(error))") }
            apply()
            DiagnosticLog.note("albums: \(checked) of \(waiting.count) checked, \(moved) moved to the artist's own")
        }
    }

    /// Does the same for one song right away, for the one on screen.
    func fixAlbum(of track: Track) async {
        guard library.isUnsettled(track), AppleMusic.isAllowed else { return }
        if let moves = try? await ownAlbums(for: [track]) { library.settle([track], moves: moves) }
    }

    private func ownAlbums(for tracks: [Track]) async throws -> [UUID: Track] {
        // The import remembers which album each song was on.
        let found = try await AppleMusic.ownAlbums(for: tracks.compactMap { track in track.appleID.map { (appleID: $0, album: library.importedAlbum(of: track.id)) } })
        var moves: [UUID: Track] = [:]
        for track in tracks { moves[track.id] = track.appleID.flatMap { found[$0] } }
        return moves
    }

    private func findGroup(_ group: [SongReference]) async throws -> [(SongReference, Track?)] {
        try await retrying {
            try await withThrowingTaskGroup(of: (SongReference, Track?).self) { tasks in
                for reference in group { tasks.addTask { (reference, try await AppleMusic.find(reference)) } }
                return try await tasks.reduce(into: []) { $0.append($1) }
            }
        }
    }

    /// Apple slows down apps that ask too fast. Waiting longer each time clears it.
    private func retrying<Found: Sendable>(_ work: @MainActor () async throws -> Found) async throws -> Found {
        var wait = 2
        while true {
            do { return try await work() }
            catch let error as AppleMusic.Failure { throw error }
            catch where wait <= 8 {
                try await Task.sleep(for: .seconds(wait))
                wait *= 2
            }
        }
    }

    private func link(_ reference: SongReference, to id: UUID) {
        for list in library.playlists where list.entries.contains(where: { $0.trackID == nil && $0.reference == reference }) {
            library.updatePlaylist(list.id) { playlist in
                for index in playlist.entries.indices where playlist.entries[index].reference == reference {
                    playlist.entries[index].trackID = playlist.entries[index].trackID ?? id
                }
            }
        }
    }
}

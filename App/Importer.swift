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

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingHistory: [ImportedListen] = []

    init(library: Library) { self.library = library }

    func addSpotifyFiles(_ urls: [URL]) {
        var lists = 0, unreadable = 0
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let content = try? SpotifyDataFile.read(data) else { unreadable += 1; continue }
            switch content {
            case .playlists(let found): add(found, origin: .spotifyFile); lists += found.count
            case .history(let listens): pendingHistory += listens
            }
        }
        if lists == 0, pendingHistory.isEmpty {
            message = "No playlists found. Pick the files named Playlist1.json and YourLibrary.json."
            return
        }
        if unreadable > 0 { message = "Skipped \(unreadable) files that hold no music." }
        findSongs()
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
    }

    func findSongs() {
        guard !isRunning else { return }
        isRunning = true
        task = Task {
            await run()
            isRunning = false
        }
    }

    func stop() { task?.cancel() }

    private func run() async {
        library.rematchMissing()
        var seen = Set<SongReference>()
        let wanted = library.playlists.flatMap(\.missing).map(\.reference).filter { seen.insert($0).inserted }
        done = 0
        total = wanted.count
        var missed = 0
        for start in stride(from: 0, to: wanted.count, by: 4) {
            if Task.isCancelled { message = "Stopped. You can pick this up again any time."; return }
            let group = Array(wanted[start..<min(start + 4, wanted.count)])
            do {
                let found = try await findGroup(group)
                for (reference, track) in found {
                    guard let track else { missed += 1; continue }
                    var saved = track
                    saved.inLibrary = true
                    let stored = library.add(saved)
                    link(reference, to: stored.id)
                }
            } catch {
                message = error.localizedDescription
                return
            }
            done += group.count
        }
        addHistory()
        message = missed == 0 ? "All songs found." : "\(missed) songs weren't found on Apple Music. They're marked in your playlists."
    }

    private func findGroup(_ group: [SongReference]) async throws -> [(SongReference, Track?)] {
        for attempt in 0..<4 {
            do {
                return try await withThrowingTaskGroup(of: (SongReference, Track?).self) { tasks in
                    for reference in group { tasks.addTask { (reference, try await AppleMusic.find(reference)) } }
                    return try await tasks.reduce(into: []) { $0.append($1) }
                }
            } catch let error as AppleMusic.Failure { throw error }
            catch where attempt < 3 {
                // Apple slows down apps that ask too fast. Waiting longer each time clears it.
                try await Task.sleep(for: .seconds(2 << attempt))
            }
        }
        return []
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

    /// Old listens from the user's own data file give the recommender a head start.
    private func addHistory() {
        let matcher = SongMatcher(tracks: library.tracks)
        library.addHistory(pendingHistory.compactMap { listen in
            guard let track = matcher.match(listen.song), track.duration > 0 else { return nil }
            let heard = listen.secondsPlayed / track.duration
            return PlayEvent(trackID: track.id, date: listen.date, heard: heard, skipped: listen.skipped ?? (heard < 0.5))
        })
        pendingHistory = []
    }
}

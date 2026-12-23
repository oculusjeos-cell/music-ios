import Foundation
import MusicCore
import MusicKit

/// The Apple Music side: search, matching, new music and saving for offline.
enum AppleMusic {
    enum Failure: LocalizedError {
        case notAllowed, noSubscription, notFound
        var errorDescription: String? {
            switch self {
            case .notAllowed: "Allow Apple Music access in Settings to play songs."
            case .noSubscription: "This needs an active Apple Music subscription."
            case .notFound: "Apple Music doesn't have this song right now."
            }
        }
    }

    static func connect() async throws {
        // Screen tests have no Apple Music account, and the permission question would block them.
        guard !ProcessInfo.processInfo.arguments.contains("-uitest") else { throw Failure.notAllowed }
        let status = MusicAuthorization.currentStatus == .notDetermined ? await MusicAuthorization.request() : MusicAuthorization.currentStatus
        guard status == .authorized else { throw Failure.notAllowed }
    }

    static func search(_ text: String, limit: Int = 20) async throws -> [MusicCore.Track] {
        try await connect()
        var request = MusicCatalogSearchRequest(term: text, types: [Song.self])
        request.limit = limit
        return try await request.response().songs.map { track(from: $0, inLibrary: false) }
    }

    static func find(_ reference: SongReference) async throws -> MusicCore.Track? {
        let clean = reference.title.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]|\s-\s.*$"#, with: "", options: .regularExpression)
        let artist = reference.artist.components(separatedBy: ", ").first ?? reference.artist
        let results = try await search("\(clean.isEmpty ? reference.title : clean) \(artist)", limit: 10)
        return SongMatcher(tracks: results).match(reference)
    }

    static func track(from song: Song, inLibrary: Bool) -> MusicCore.Track {
        var quality = AudioQuality.lossy
        if song.audioVariants?.contains(.lossless) == true { quality = .lossless }
        if song.audioVariants?.contains(.highResolutionLossless) == true { quality = .hiRes }
        return MusicCore.Track(title: song.title, artist: song.artistName, album: song.albumTitle ?? "",
                               genre: song.genreNames.first { $0 != "Music" },
                               year: song.releaseDate.map { Calendar.current.component(.year, from: $0) },
                               trackNumber: song.trackNumber, duration: song.duration ?? 0, appleID: song.id.rawValue,
                               artworkURL: song.artwork?.url(width: 600, height: 600), quality: quality, inLibrary: inLibrary)
    }

    /// Playable songs, in the order asked for. Downloaded copies are used first because they need no connection.
    static func playable(_ tracks: [MusicCore.Track]) async throws -> [(track: MusicCore.Track, song: Song)] {
        try await connect()
        var found: [String: Song] = [:]
        let offline = tracks.filter(\.isAppleDownload)
        if !offline.isEmpty {
            let downloads = try await downloadedSongs()
            for track in offline { found[track.appleID ?? ""] = downloads[songKey(track.title, track.artist, track.album)] }
        }
        let missing = tracks.compactMap(\.appleID).filter { found[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 100) {
            let ids = missing[start..<min(start + 100, missing.count)].map { MusicItemID($0) }
            do {
                for song in try await MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids).response().items {
                    found[song.id.rawValue] = song
                }
            } catch where !found.isEmpty { break }
        }
        return tracks.compactMap { track in track.appleID.flatMap { found[$0] }.map { (track, $0) } }
    }

    // MARK: Offline

    private static func songKey(_ title: String, _ artist: String, _ album: String) -> String { "\(title)|\(artist)|\(album)".lowercased() }

    private static func downloadedSongs() async throws -> [String: Song] {
        var request = MusicLibraryRequest<Song>()
        request.includeOnlyDownloadedContent = true
        request.limit = 10_000
        let songs = try await request.response().items
        return Dictionary(songs.map { (songKey($0.title, $0.artistName, $0.albumTitle ?? ""), $0) }, uniquingKeysWith: { a, _ in a })
    }

    @MainActor
    static func refreshDownloads(in library: Library) async {
        guard MusicAuthorization.currentStatus == .authorized, let songs = try? await downloadedSongs() else { return }
        library.setAppleDownloads { $0.appleID != nil && songs[songKey($0.title, $0.artist, $0.album)] != nil }
    }

    /// Puts songs in a playlist in Apple's Music app, where they can be downloaded. Only that app can download them.
    static func sendToMusicApp(_ tracks: [MusicCore.Track], name: String) async throws {
        let songs = try await playable(tracks.filter { !$0.isAppleDownload }).map(\.song)
        guard !songs.isEmpty else { throw Failure.notFound }
        _ = try await MusicLibrary.shared.createPlaylist(name: name, description: "Tap download to keep these offline.", items: songs)
    }

    // MARK: New music

    /// Songs by artists close to the ones the user plays, for the recommender to rank.
    static func discover(near tracks: [MusicCore.Track]) async -> [MusicCore.Track] {
        await withTaskGroup(of: [MusicCore.Track].self) { group in
            for appleID in tracks.compactMap(\.appleID).prefix(6) {
                group.addTask { (try? await discover(nearSong: appleID)) ?? [] }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    private static func discover(nearSong id: String) async throws -> [MusicCore.Track] {
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.artists]
        guard let artist = try await request.response().items.first?.artists?.first else { return [] }
        let similar = try await artist.with([.similarArtists]).similarArtists ?? []
        var songs: [MusicCore.Track] = []
        for other in similar.shuffled().prefix(3) {
            songs += try await other.with([.topSongs]).topSongs?.prefix(5).map { track(from: $0, inLibrary: false) } ?? []
        }
        return songs
    }
}

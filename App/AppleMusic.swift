import Foundation
import MusicCore
import MusicKit

/// The Apple Music side: search, matching, new music and saving for offline.
enum AppleMusic {
    enum Failure: LocalizedError {
        case notAllowed, noSubscription, notFound, noArtist
        var errorDescription: String? {
            switch self {
            case .notAllowed: "Allow Apple Music access in Settings to play songs."
            case .noSubscription: "This needs an active Apple Music subscription."
            case .notFound: "Apple Music doesn't have this song right now."
            case .noArtist: "This artist isn't on Apple Music."
            }
        }
    }

    /// Apple turned the app away, so asking for another song would fail too.
    static func isRefusal(_ error: Error) -> Bool { error is Failure || error is MusicTokenRequestError }

    /// Says in plain words why Apple Music refused, with the codes at the end so a screenshot is enough to find the cause.
    static func explain(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.localizedDescription }
        let reason = switch error {
        case let token as MusicTokenRequestError:
            switch token {
            case .privacyAcknowledgementRequired: "Open Apple's Music app once and accept what it asks, then try again."
            case .userNotSignedIn: "This phone isn't signed in to Apple Music. Sign in in the Music app, then try again."
            case .permissionDenied: "Allow Apple Music for beatsnav in Settings, then try again."
            default: "Apple isn't accepting beatsnav yet. MusicKit may be switched off for it on Apple's developer site."
            }
        case is URLError: "There was a connection problem. Check your internet and try again."
        default: (error as NSError).domain.contains("Music") ? "Apple Music gave an error. Try again in a minute." : error.localizedDescription
        }
        var codes: [String] = [], next: NSError? = error as NSError
        while let current = next, codes.count < 4 {
            codes.append("\(current.domain) \(current.code)")
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return "\(reason) (\(codes.joined(separator: ", ")))"
    }

    /// Whether Apple Music can be asked without a question to the user first.
    static var isAllowed: Bool { MusicAuthorization.currentStatus == .authorized && !ProcessInfo.processInfo.arguments.contains("-uitest") }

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

    /// Finds recordings by their worldwide code. Exact, and 25 songs at a time.
    static func find(isrcs: [String]) async throws -> [String: [SongCopy]] {
        try await connect()
        var request = MusicCatalogResourceRequest<Song>(matching: \.isrc, memberOf: isrcs)
        request.properties = [.albums]
        var found: [String: [SongCopy]] = [:], part = try await request.response().items
        while true {
            for song in part { if let isrc = song.isrc?.uppercased() { found[isrc, default: []].append(copy(from: song)) } }
            guard part.hasNextBatch, let next = try await part.nextBatch(), !next.isEmpty else { return found }
            part = next
        }
    }

    /// The songs with these numbers, each with whose release it is on and its worldwide code.
    static func copies(appleIDs: [String]) async throws -> [String: (copy: SongCopy, isrc: String?)] {
        try await connect()
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: appleIDs.map { MusicItemID($0) })
        request.properties = [.albums]
        return Dictionary(try await request.response().items.map { ($0.id.rawValue, (copy(from: $0), $0.isrc?.uppercased())) }, uniquingKeysWith: { a, _ in a })
    }

    /// Looks for the same song by name, for when the artist's own album has it under another code.
    static func copies(named reference: SongReference) async throws -> [SongCopy] {
        let found = try await search("\(reference.title) \(reference.artist)", limit: 15).compactMap(\.appleID)
        return found.isEmpty ? [] : try await copies(appleIDs: found).values.map(\.copy)
    }

    /// For songs that are on a compilation: the same recording on the artist's own album. Songs that are fine, or that the
    /// artist never released on their own, are left out.
    static func ownAlbums(for songs: [(appleID: String, album: String?)]) async throws -> [String: MusicCore.Track] {
        let current = try await copies(appleIDs: songs.map(\.appleID))
        let astray = songs.filter { song in current[song.appleID].map { $0.copy.home != .own } ?? false }
        var result: [String: MusicCore.Track] = [:]
        // Popular songs are on dozens of compilations, so only a few are asked about at once.
        for start in stride(from: 0, to: astray.count, by: 5) {
            let group = astray[start..<min(start + 5, astray.count)]
            let codes = Array(Set(group.compactMap { current[$0.appleID]?.isrc }))
            let byCode = codes.isEmpty ? [:] : try await find(isrcs: codes)
            for song in group {
                guard let (now, isrc) = current[song.appleID] else { continue }
                let reference = SongReference(title: now.track.title, artist: now.track.artist, album: song.album ?? "", duration: now.track.duration)
                var better = SongCopy.move(now, among: isrc.flatMap { byCode[$0] } ?? [], for: reference)
                if better?.home != .own, let named = SongCopy.move(better ?? now, among: try await copies(named: reference), for: reference) { better = named }
                if let better { result[song.appleID] = better.track }
            }
        }
        return result
    }

    private static func copy(from song: Song) -> SongCopy {
        let album = song.albums?.first
        // Without an answer about the album, the song is taken to be fine where it is.
        let home = album.map { SongCopy.home(albumArtist: $0.artistName, isCompilation: $0.isCompilation == true, artist: song.artistName) } ?? .own
        return SongCopy(track: track(from: song, inLibrary: true), home: home, isSingle: album?.isSingle == true,
                        isExplicit: song.contentRating == .explicit, released: album?.releaseDate ?? song.releaseDate)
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

    /// Playable songs, in the order asked for. Downloaded copies come first because they need no connection. The rest play from
    /// the catalog, so the cover and album are the ones shown here, or from the user's library if the catalog can't be reached.
    static func playable(_ tracks: [MusicCore.Track]) async throws -> [(track: MusicCore.Track, song: Song)] {
        try await connect()
        var found: [UUID: Song] = [:]
        func useLibrary(_ tracks: [MusicCore.Track]) async {
            let ids = tracks.compactMap(\.libraryID).map { MusicItemID($0) }
            guard !ids.isEmpty else { return }
            var request = MusicLibraryRequest<Song>()
            request.filter(matching: \.id, memberOf: ids)
            let songs = (try? await request.response().items).map { Array($0) } ?? []
            let byID = Dictionary(songs.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { a, _ in a })
            for track in tracks { found[track.id] = track.libraryID.flatMap { byID[$0] } }
        }
        await useLibrary(tracks.filter { $0.isAppleDownload || $0.appleID == nil })
        let missing = tracks.filter { found[$0.id] == nil }
        var problem: Error?
        do {
            let catalog = try await catalogSongs(missing.compactMap(\.appleID))
            for track in missing { found[track.id] = track.appleID.flatMap { catalog[$0] } }
        } catch { problem = error }
        await useLibrary(missing.filter { found[$0.id] == nil })
        if let problem, found.isEmpty { throw problem }
        return tracks.compactMap { track in found[track.id].map { (track, $0) } }
    }

    private static func catalogSongs(_ ids: [String]) async throws -> [String: Song] {
        var found: [String: Song] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = ids[start..<min(start + 100, ids.count)].map { MusicItemID($0) }
            for song in try await MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: batch).response().items { found[song.id.rawValue] = song }
        }
        return found
    }

    // MARK: The user's library

    /// Everything in the user's Apple Music library, including what Apple's Spotify transfer put there.
    static func userLibrary() async throws -> (songs: [MusicCore.Track], playlists: [ApplePlaylist]) {
        try await connect()
        var songRequest = MusicLibraryRequest<Song>()
        songRequest.limit = 50_000
        let songs = try await songRequest.response().items.map(libraryTrack)
        var listRequest = MusicLibraryRequest<MusicKit.Playlist>()
        listRequest.limit = 5_000
        var playlists: [ApplePlaylist] = []
        for list in try await listRequest.response().items {
            guard var page = try? await list.with([.tracks], preferredSource: .library).tracks else { continue }
            var tracks = Array(page)
            while page.hasNextBatch, let next = try? await page.nextBatch() { tracks += next; page = next }
            playlists.append(ApplePlaylist(id: list.id.rawValue, name: list.name, songs: tracks.compactMap {
                if case .song(let song) = $0 { return libraryTrack(song) }
                return nil
            }))
        }
        return (songs, playlists)
    }

    private static func libraryTrack(_ song: Song) -> MusicCore.Track {
        var track = track(from: song, inLibrary: true)
        track.libraryID = song.id.rawValue
        track.appleID = catalogID(song)
        // Library covers use an address only Apple's own views can open, and library songs don't state their quality.
        if track.artworkURL?.scheme != "https" { track.artworkURL = nil }
        if song.audioVariants == nil { track.quality = nil }
        return track
    }

    /// A library song knows its catalog id only inside its play parameters.
    private static func catalogID(_ song: Song) -> String? {
        guard let parameters = song.playParameters, let data = try? JSONEncoder().encode(parameters),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = fields["catalogId"] else { return nil }
        return "\(id)"
    }

    /// Looks up covers, genres and quality in the catalog for songs that lack them.
    static func details(for tracks: [MusicCore.Track]) async throws -> [UUID: MusicCore.Track] {
        let catalog = try await catalogSongs(tracks.compactMap(\.appleID))
        var result: [UUID: MusicCore.Track] = [:]
        for track in tracks { result[track.id] = track.appleID.flatMap { catalog[$0] }.map { AppleMusic.track(from: $0, inLibrary: true) } }
        return result
    }

    /// Songs by their numbers in Apple's catalog, a hundred per request.
    static func tracks(appleIDs: [String]) async throws -> [String: MusicCore.Track] {
        try await connect()
        return try await catalogSongs(appleIDs).mapValues { track(from: $0, inLibrary: false) }
    }

    // MARK: Offline

    private static func songKey(_ title: String, _ artist: String, _ album: String) -> String { "\(title)|\(artist)|\(album)".lowercased() }

    @MainActor
    static func refreshDownloads(in library: Library) async {
        guard MusicAuthorization.currentStatus == .authorized else { return }
        var request = MusicLibraryRequest<Song>()
        request.includeOnlyDownloadedContent = true
        request.limit = 50_000
        guard let songs = try? await request.response().items else { return }
        let ids = Set(songs.map(\.id.rawValue))
        let byName = Dictionary(songs.map { (songKey($0.title, $0.artistName, $0.albumTitle ?? ""), $0.id.rawValue) }, uniquingKeysWith: { a, _ in a })
        let byTitle = Dictionary(songs.map { (songKey($0.title, $0.artistName, ""), $0.id.rawValue) }, uniquingKeysWith: { a, _ in a })
        library.setAppleDownloads { track in
            guard track.isOnAppleMusic else { return nil }
            if let id = track.libraryID, ids.contains(id) { return id }
            // A song that moved to the artist's own album may be downloaded from the one it was on before.
            return byName[songKey(track.title, track.artist, track.album)] ?? byTitle[songKey(track.title, track.artist, "")]
        }
    }

    /// Puts songs in a playlist in Apple's Music app, where they can be downloaded. Only that app can download them.
    /// Returns the new playlist's id.
    static func sendToMusicApp(_ tracks: [MusicCore.Track], name: String) async throws -> String {
        let songs = try await playable(tracks).map(\.song)
        guard !songs.isEmpty else { throw Failure.notFound }
        return try await MusicLibrary.shared.createPlaylist(name: name, description: "Tap download to keep these offline.", items: songs).id.rawValue
    }

    // MARK: New music

    /// Songs by artists close to the ones the user plays, for the recommender to rank.
    /// `withOwnSongs` also takes songs by the same artists.
    static func discover(near tracks: [MusicCore.Track], withOwnSongs: Bool = false) async -> [MusicCore.Track] {
        if ProcessInfo.processInfo.arguments.contains("-uitest") { return sampleFinds }
        return await withTaskGroup(of: [MusicCore.Track].self) { group in
            for appleID in tracks.compactMap(\.appleID).prefix(10) {
                group.addTask { (try? await discover(nearSong: appleID, withOwnSongs: withOwnSongs)) ?? [] }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    private static let sampleFinds = [("Glass Harbor", "Neon Atlas"), ("Long Way Up", "Mira Vale"), ("Copper Sky", "The Foxgloves")].map {
        MusicCore.Track(title: $0.0, artist: $0.1, genre: "Indie", year: 2025, duration: 201, appleID: $0.0, inLibrary: false)
    }

    private static func discover(nearSong id: String, withOwnSongs: Bool) async throws -> [MusicCore.Track] {
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.artists]
        guard let artist = try await request.response().items.first?.artists?.first else { return [] }
        let similar = try await artist.with([.similarArtists]).similarArtists ?? []
        var songs: [MusicCore.Track] = []
        if withOwnSongs, let own = try? await artist.with([.topSongs]).topSongs { songs += own.shuffled().prefix(6).map { track(from: $0, inLibrary: false) } }
        for other in similar.shuffled().prefix(3) {
            songs += try await other.with([.topSongs]).topSongs?.prefix(5).map { track(from: $0, inLibrary: false) } ?? []
        }
        return songs
    }
}

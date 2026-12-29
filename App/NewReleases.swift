import Foundation
import MusicCore
import MusicKit
import Observation

/// New albums and singles from the artists the user listens to most.
@MainActor @Observable
final class NewReleases {
    struct Release: Codable, Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var artist: String
        var date: Date
        var artworkURL: URL?
        /// Something to draw the cover from.
        var cover: MusicCore.Track { MusicCore.Track(title: title, artist: artist, album: title, artworkURL: artworkURL) }

        init(id: String, title: String, artist: String, date: Date, artworkURL: URL? = nil) {
            self.id = id
            self.title = title
            self.artist = artist
            self.date = date
            self.artworkURL = artworkURL
        }

        init(_ album: Album) {
            self.init(id: album.id.rawValue, title: album.title, artist: album.artistName, date: album.releaseDate ?? .distantPast,
                      artworkURL: album.artwork?.url(width: 600, height: 600))
        }

        /// The album a song is on. Apple is asked which one it is when the page opens.
        init?(albumOf track: MusicCore.Track) {
            guard let song = track.appleID else { return nil }
            self.init(id: Self.songMark + song, title: track.album.isEmpty ? track.title : track.album, artist: track.artist,
                      date: .distantPast, artworkURL: track.artworkURL)
        }

        private static let songMark = "song:"
        var songID: String? { id.hasPrefix(Self.songMark) ? String(id.dropFirst(Self.songMark.count)) : nil }
    }

    private struct Saved: Codable {
        var checked = Date.distantPast
        var releases: [Release] = []
        /// Apple's ids of artists already looked up, by name.
        var artists: [String: String] = [:]
    }

    private(set) var releases: [Release] = []
    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: "releases.json")
    private static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uitest") }

    init() {
        if Self.isUITest { releases = Self.sample; return }
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Saved.self, from: data) { saved = kept }
        releases = Self.recent(saved.releases)
    }

    /// Asks Apple at most twice a day, unless the user pulls to refresh.
    func refresh(from library: Library, now: Bool = false) async {
        guard !Self.isUITest, !isChecking, MusicAuthorization.currentStatus == .authorized,
              Date().timeIntervalSince(saved.checked) > (now ? 60 : 12 * 3600) else { return }
        let wanted = library.topArtists(80)
        guard !wanted.isEmpty else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            try await findArtists(wanted.filter { saved.artists[$0.name] == nil })
            var answers = 0, found: [Release] = []
            let ids = Array(Set(wanted.compactMap { saved.artists[$0.name] }))
            // A few at a time, so playback and covers aren't held up.
            for start in stride(from: 0, to: ids.count, by: 4) {
                await withTaskGroup(of: (Bool, Release?).self) { group in
                    for id in ids[start..<min(start + 4, ids.count)] { group.addTask { await Self.latest(ofArtist: id) } }
                    for await (answered, release) in group {
                        if answered { answers += 1 }
                        if let release { found.append(release) }
                    }
                }
            }
            DiagnosticLog.note("new releases: \(wanted.count) artists, \(answers) answers, \(Self.recent(found).count) recent")
            guard answers > 0 else { return }
            // With a bad connection some artists give no answer, so what was known about them stays.
            let known = Set(found.map(\.id))
            saved.releases = Self.recent(found + saved.releases.filter { !known.contains($0.id) })
            if answers * 2 > ids.count { saved.checked = Date() }
            releases = saved.releases
            try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
        } catch { DiagnosticLog.note("new releases: \(DiagnosticLog.describe(error))") }
    }

    /// Goes from a song the user has to the artist behind it, which can't be confused with another of the same name.
    private func findArtists(_ unknown: [(name: String, songID: String)]) async throws {
        for start in stride(from: 0, to: unknown.count, by: 25) {
            let batch = unknown[start..<min(start + 25, unknown.count)]
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: batch.map { MusicItemID($0.songID) })
            request.properties = [.artists]
            let songs = Dictionary(try await request.response().items.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { a, _ in a })
            for (name, songID) in batch {
                guard let artists = songs[songID]?.artists else { continue }
                saved.artists[name] = (artists.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? artists.first)?.id.rawValue
            }
        }
    }

    private nonisolated static func latest(ofArtist id: String) async -> (Bool, Release?) {
        var request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.latestRelease]
        guard let artist = try? await request.response().items.first else { return (false, nil) }
        guard let album = artist.latestRelease, album.releaseDate != nil else { return (true, nil) }
        return (true, Release(album))
    }

    /// The last three months, newest first. Albums that are only announced can't be played yet.
    private static func recent(_ all: [Release]) -> [Release] {
        let now = Date()
        return all.filter { $0.date <= now && now.timeIntervalSince($0.date) < 90 * 86_400 }.sorted { ($0.date, $1.title) > ($1.date, $0.title) }
    }

    /// The release with its details filled in, and its songs in order.
    static func open(_ release: Release) async throws -> (release: Release, songs: [MusicCore.Track]) {
        if isUITest {
            return (release, ["Signal", "Harbor Lights", "Second Wind"].map {
                MusicCore.Track(title: $0, artist: release.artist, album: release.title, duration: 200, appleID: "\(release.id) \($0)", inLibrary: false)
            })
        }
        try await AppleMusic.connect()
        var id = release.id
        if var songID = release.songID {
            // A song matched to a compilation still opens the artist's own album.
            if let own = try? await AppleMusic.ownAlbums(for: [(songID, nil)])[songID]?.appleID { songID = own }
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(songID))
            request.properties = [.albums]
            let albums = try await request.response().items.first?.albums
            guard let album = albums?.first(where: { $0.title == release.title }) ?? albums?.first else { throw AppleMusic.Failure.notFound }
            id = album.id.rawValue
        }
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.tracks]
        guard let album = try await request.response().items.first, var part = album.tracks else { throw AppleMusic.Failure.notFound }
        var tracks = Array(part)
        while part.hasNextBatch, let next = try await part.nextBatch() { tracks += next; part = next }
        return (Release(album), tracks.compactMap { if case .song(let song) = $0 { AppleMusic.track(from: song, inLibrary: false) } else { nil } })
    }

    private static let sample = [("Harbor Lights", "Mira Vale", 2), ("Overpass", "The Lanterns", 9), ("Small Hours", "Odette Finch", 21)].map {
        Release(id: $0.0, title: $0.0, artist: $0.1, date: Date(timeIntervalSinceNow: Double(-$0.2) * 86_400))
    }
}

import Foundation
import MusicCore
import MusicKit
import Observation

/// An artist to open. The song leads to the right one of several artists with the same name.
struct ArtistRef: Hashable, Identifiable, Sendable {
    var name: String
    var appleID: String?
    var songID: String?
    var artworkURL: URL?
    var id: String { appleID ?? name.lowercased() }
    /// Something to draw the photo from.
    var cover: MusicCore.Track { MusicCore.Track(title: name, artist: name, artworkURL: artworkURL) }
}

extension MusicCore.Track {
    /// Everyone on the song, going by its names alone.
    var namedArtists: [ArtistRef] { ArtistNames.split(artist, title: title).map { ArtistRef(name: $0, songID: appleID) } }
}

/// Everything Apple Music has by one artist.
struct ArtistPage: Sendable {
    var artist: ArtistRef
    var genre: String?
    var topSongs: [MusicCore.Track] = []
    /// Albums, singles and so on, each newest first. Empty ones are left out.
    var shelves: [Shelf] = []
    var similar: [ArtistRef] = []

    struct Shelf: Hashable, Identifiable, Sendable {
        var title: String
        var releases: [NewReleases.Release]
        var id: String { title }
    }

    private static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uitest") }

    static func load(_ ref: ArtistRef) async throws -> ArtistPage {
        if isUITest { return sample(ref) }
        try await AppleMusic.connect()
        let found = try await find(ref)
        let full = try await found.with([.topSongs, .albums, .fullAlbums, .singles, .liveAlbums, .compilationAlbums, .appearsOnAlbums, .similarArtists])
        async let everything = all(full.albums), albums = all(full.fullAlbums), singles = all(full.singles), live = all(full.liveAlbums)
        async let collections = all(full.compilationAlbums), guest = all(full.appearsOnAlbums), songs = all(full.topSongs, upTo: 50)
        var page = ArtistPage(artist: ArtistRef(name: found.name, appleID: found.id.rawValue, artworkURL: found.artwork?.url(width: 600, height: 600)))
        page.genre = found.genreNames?.first { $0 != "Music" }
        page.topSongs = await songs.map { AppleMusic.track(from: $0, inLibrary: false) }
        // Apple's sorted lists can miss a release that the full list has.
        let sorted = await (albums, singles, live, collections)
        let known = Set((sorted.0 + sorted.1 + sorted.2 + sorted.3).map(\.id)), rest = await everything.filter { !known.contains($0.id) }
        page.shelves = [
            Shelf(title: "Albums", releases: tidy(sorted.0 + rest.filter { $0.isSingle != true && $0.isCompilation != true })),
            Shelf(title: "Singles and EPs", releases: tidy(sorted.1 + rest.filter { $0.isSingle == true })),
            Shelf(title: "Live", releases: tidy(sorted.2)),
            Shelf(title: "Collections", releases: tidy(sorted.3 + rest.filter { $0.isSingle != true && $0.isCompilation == true })),
            Shelf(title: "Appears on", releases: tidy(await guest)),
        ].filter { !$0.releases.isEmpty }
        page.similar = full.similarArtists?.map { ArtistRef(name: $0.name, appleID: $0.id.rawValue, artworkURL: $0.artwork?.url(width: 600, height: 600)) } ?? []
        return page
    }

    private static func find(_ ref: ArtistRef) async throws -> Artist {
        if let id = ref.appleID {
            if let artist = try await MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: MusicItemID(id)).response().items.first { return artist }
        }
        let name = ArtistNames.plain(ref.name)
        if let songID = ref.songID {
            let artists = (try? await Self.artists(onSong: songID)) ?? []
            if let artist = artists.first(where: { ArtistNames.plain($0.name) == name }) { return artist }
            // "A & B" on the song can be two artists on Apple Music.
            if let artist = artists.first(where: { name.contains(ArtistNames.plain($0.name)) }) { return artist }
        }
        var request = MusicCatalogSearchRequest(term: ref.name, types: [Artist.self])
        request.limit = 10
        guard let artist = try await request.response().artists.first(where: { ArtistNames.plain($0.name) == name }) else { throw AppleMusic.Failure.noArtist }
        return artist
    }

    private static func artists(onSong id: String) async throws -> [Artist] {
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.artists]
        return try await request.response().items.first?.artists.map { Array($0) } ?? []
    }

    /// Everyone on a song as Apple lists them, which also tells the two artists in "A & B" apart from a band called that.
    static func credits(for track: MusicCore.Track) async -> [ArtistRef] {
        if isUITest { return track.namedArtists + (track.artist == "Kaito Reyes" ? [] : [ArtistRef(name: "Kaito Reyes")]) }
        guard let songID = track.appleID, MusicAuthorization.currentStatus == .authorized else { return [] }
        return ((try? await artists(onSong: songID)) ?? []).map { ArtistRef(name: $0.name, appleID: $0.id.rawValue, songID: songID) }
    }

    /// Apple hands out long lists in parts.
    private static func all<Item: MusicItem>(_ first: MusicItemCollection<Item>?, upTo limit: Int = 400) async -> [Item] {
        guard var part = first else { return [] }
        var items = Array(part)
        while items.count < limit, part.hasNextBatch, let next = try? await part.nextBatch(), !next.isEmpty { items += next; part = next }
        return Array(items.prefix(limit))
    }

    /// Newest first. Apple lists the clean and the explicit version of an album apart, and one is enough.
    private static func tidy(_ albums: [Album]) -> [NewReleases.Release] {
        var kept: [Album] = [], places: [String: Int] = [:]
        for album in albums {
            let key = "\(album.title.lowercased())|\(album.artistName.lowercased())|\(album.trackCount)"
            if let place = places[key] {
                if album.contentRating == .explicit { kept[place] = album }
            } else { places[key] = kept.count; kept.append(album) }
        }
        return kept.map { NewReleases.Release($0) }.sorted { ($0.date, $1.title) > ($1.date, $0.title) }
    }

    private static func sample(_ ref: ArtistRef) -> ArtistPage {
        func releases(_ names: [(String, Int)]) -> [NewReleases.Release] {
            names.map { .init(id: $0.0, title: $0.0, artist: ref.name, date: Calendar.current.date(from: DateComponents(year: $0.1, month: 5, day: 3))!) }
        }
        let songs = ["Paper Boats", "Undertow", "Slow Orbit", "Salt Lines", "Lanterns Out", "Northbound"]
        return ArtistPage(artist: ref, genre: "Indie", topSongs: songs.map {
            MusicCore.Track(title: $0, artist: ref.name, album: "Low Tide", genre: "Indie", year: 2021, duration: 205, appleID: $0, quality: .lossless, inLibrary: false)
        }, shelves: [.init(title: "Albums", releases: releases([("High Water", 2025), ("Low Tide", 2021), ("First Light", 2018)])),
                     .init(title: "Singles and EPs", releases: releases([("Undertow", 2024), ("Salt Lines", 2023)]))],
           similar: ["Juniper Lane", "Odette Finch", "Neon Atlas"].map { ArtistRef(name: $0) })
    }
}

/// Where each tab is, so anything can open a page: a menu, a shelf or the full player.
@MainActor @Observable
final class Navigator {
    enum Tab: Hashable { case home, library, search }
    enum Route: Hashable {
        case artist(ArtistRef), release(NewReleases.Release), group(Library.Group), playlist(UUID), stats, settings
        case songs(title: String, [MusicCore.Track]), savedSongs(ArtistRef), releases(ArtistPage.Shelf)
    }

    var tab = Tab.home
    var paths: [Tab: [Route]] = [:]
    var showsPlayer = false

    func open(_ route: Route) {
        showsPlayer = false
        if let top = paths[tab]?.last, Self.isSame(top, route) { return }
        paths[tab, default: []].append(route)
    }

    /// Opens the album a song is on.
    func openAlbum(of track: MusicCore.Track) { if let album = NewReleases.Release(albumOf: track) { open(.release(album)) } }

    private static func isSame(_ a: Route, _ b: Route) -> Bool {
        if case .artist(let a) = a, case .artist(let b) = b {
            return ArtistNames.plain(a.name) == ArtistNames.plain(b.name) && (a.appleID == nil || b.appleID == nil || a.appleID == b.appleID)
        }
        return a == b
    }
}

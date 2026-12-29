import XCTest
@testable import MusicCore

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

final class MatcherTests: XCTestCase {
    func testMatchesAcrossRemasterFeaturesAndAccents() {
        let a = Track(title: "Halo (feat. Someone)", artist: "Beyonc\u{e9}", duration: 261)
        let b = Track(title: "Dreams", artist: "Fleetwood Mac", duration: 257)
        let matcher = SongMatcher(tracks: [a, b])
        XCTAssertEqual(matcher.match(SongReference(title: "Halo", artist: "Beyonce", duration: 262))?.id, a.id)
        XCTAssertEqual(matcher.match(SongReference(title: "Dreams - 2004 Remaster", artist: "Fleetwood Mac"))?.id, b.id)
    }

    func testNeverSwapsInALiveTakeOrWrongArtist() {
        let live = Track(title: "Dreams (Live)", artist: "Fleetwood Mac")
        let other = Track(title: "Dreams", artist: "The Cranberries")
        XCTAssertNil(SongMatcher(tracks: [live, other]).match(SongReference(title: "Dreams", artist: "Fleetwood Mac")))
    }

    func testPicksClosestDuration() {
        let long = Track(title: "Song", artist: "A", duration: 215), exact = Track(title: "Song", artist: "A", duration: 200)
        XCTAssertEqual(SongMatcher(tracks: [long, exact]).match(SongReference(title: "Song", artist: "A, B", duration: 201))?.id, exact.id)
    }

    func testPrefersBetterAudio() {
        let lossy = Track(title: "Song", artist: "A", duration: 200, quality: .lossy)
        let hiRes = Track(title: "Song", artist: "A", duration: 201, quality: .hiRes)
        for order in [[lossy, hiRes], [hiRes, lossy]] {
            XCTAssertEqual(SongMatcher(tracks: order).match(SongReference(title: "Song", artist: "A", duration: 200))?.id, hiRes.id)
        }
    }

    func testPrefersTheArtistsOwnAlbum() {
        func copy(_ album: String, _ home: SongCopy.Home, _ duration: Double = 268, single: Bool = false, explicit: Bool = false, quality: AudioQuality = .lossless) -> SongCopy {
            SongCopy(track: Track(title: "FEAR", artist: "NF", album: album, duration: duration, quality: quality), home: home, isSingle: single, isExplicit: explicit)
        }
        XCTAssertEqual(SongCopy.home(albumArtist: "Various Artists", isCompilation: true, artist: "NF"), .elsewhere)
        XCTAssertEqual(SongCopy.home(albumArtist: "NF", isCompilation: false, artist: "NF"), .own)
        XCTAssertEqual(SongCopy.home(albumArtist: "NF", isCompilation: true, artist: "NF & Guest"), .ownCollection)
        let reference = SongReference(title: "FEAR", artist: "NF", album: "FEAR", duration: 268)
        let best = copy("Best Of 2026", .elsewhere, quality: .hiRes), ep = copy("FEAR - EP", .own), single = copy("Other - Single", .own, single: true)
        for order in [[best, ep, single], [single, ep, best]] {
            XCTAssertEqual(SongCopy.best(order, for: reference)?.track.album, "FEAR - EP")
            XCTAssertEqual(SongCopy.move(best, among: order, for: reference)?.track.album, "FEAR - EP")
        }
        // Another cut, a clean version, or nothing better: the song stays where it is.
        XCTAssertNil(SongCopy.move(best, among: [copy("Long", .own, 280), copy("Explicit", .own, explicit: true), copy("Hits", .elsewhere)], for: reference))
        XCTAssertNil(SongCopy.move(ep, among: [single], for: reference))
        XCTAssertEqual(SongCopy.best([best], for: reference)?.track.album, "Best Of 2026")
        XCTAssertEqual(SongCopy.best([copy("Long", .own, 280), best], for: reference)?.track.album, "Best Of 2026")
    }

    func testNonLatinTitles() {
        let track = Track(title: "\u{591c}\u{306b}\u{99c6}\u{3051}\u{308b}", artist: "YOASOBI")
        XCTAssertEqual(SongMatcher(tracks: [track]).match(SongReference(title: track.title, artist: "YOASOBI"))?.id, track.id)
    }
}

final class SpotifyImportTests: XCTestCase {
    func testPlaylistFileSkipsPodcasts() throws {
        let json = #"{"playlists":[{"name":"Gym","lastModifiedDate":"2026-01-01","items":[{"track":{"trackName":"T","artistName":"A","albumName":"L","trackUri":"x"},"episode":null,"localTrack":null,"addedDate":"2026-01-01"},{"track":null,"episode":{"episodeName":"E"}}],"description":null,"numberOfFollowers":0}]}"#
        XCTAssertEqual(try SpotifyDataFile.read(Data(json.utf8)),
                       .playlists([ImportedPlaylist(name: "Gym", songs: [SongReference(title: "T", artist: "A", album: "L")])]))
    }

    func testLikedSongs() throws {
        let json = #"{"tracks":[{"artist":"A","album":"L","track":"T","uri":"x"}],"albums":[],"shows":[]}"#
        guard case .playlists(let lists) = try SpotifyDataFile.read(Data(json.utf8)) else { return XCTFail() }
        XCTAssertTrue(lists[0].isLikedSongs)
        XCTAssertEqual(lists[0].songs.count, 1)
    }

    func testBothHistoryFormats() throws {
        let short = #"[{"endTime":"2026-03-01 10:05","artistName":"A","trackName":"T","msPlayed":180000}]"#
        let long = #"[{"ts":"2026-03-01T10:05:00Z","ms_played":4000,"master_metadata_track_name":"T","master_metadata_album_artist_name":"A","master_metadata_album_album_name":"L","skipped":true},{"ts":"2026-03-01T10:05:00Z","ms_played":4000,"master_metadata_track_name":null,"master_metadata_album_artist_name":null}]"#
        guard case .history(let a) = try SpotifyDataFile.read(Data(short.utf8)),
              case .history(let b) = try SpotifyDataFile.read(Data(long.utf8)) else { return XCTFail() }
        XCTAssertEqual(a.count, 1); XCTAssertEqual(b.count, 1)
        XCTAssertEqual(a[0].date, b[0].date)
        XCTAssertEqual(a[0].secondsPlayed, 180)
        XCTAssertEqual(b[0].skipped, true)
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try SpotifyDataFile.read(Data(#"{"hello":1}"#.utf8)))
        XCTAssertThrowsError(try SpotifyDataFile.read(Data(#"[{"hello":1}]"#.utf8)))
    }

    func testAPIPlaylistPage() throws {
        let json = #"{"items":[{"item":{"name":"T","artists":[{"name":"A"},{"name":"B"}],"album":{"name":"L"},"duration_ms":1000}},{"item":{"name":"Episode"}},{"item":null}],"next":null}"#
        let page = try JSONDecoder().decode(SpotifyAPI.Page<SpotifyAPI.PlaylistItem>.self, from: Data(json.utf8))
        XCTAssertEqual(page.items.compactMap { $0.song?.reference },
                       [SongReference(title: "T", artist: "A, B", album: "L", duration: 1)])
    }
}

final class QueueTests: XCTestCase {
    let ids = (0..<5).map { _ in UUID() }

    func testManualQueueComesFirstAndBackWorks() {
        var q = PlayQueue()
        q.play(ids, startingAt: 1)
        let extra = UUID()
        q.addToQueue(extra)
        XCTAssertEqual(q.advance(), extra)
        XCTAssertEqual(q.advance(), ids[2])
        XCTAssertEqual(q.goBack(), extra)
        XCTAssertEqual(q.advance(), ids[2])
    }

    func testShuffleKeepsEverySongAndTurnsOffCleanly() {
        var q = PlayQueue()
        q.setShuffle(true)
        q.play(ids, startingAt: 2)
        XCTAssertEqual(q.current, ids[2])
        XCTAssertEqual(Set(q.upNext), Set(ids).subtracting([ids[2]]))
        q.setShuffle(false)
        XCTAssertEqual(q.upNext, [ids[3], ids[4]])
    }

    func testJumpAhead() {
        var q = PlayQueue()
        q.play(ids)
        XCTAssertEqual(q.jump(to: ids[2]), [ids[0], ids[1]])
        XCTAssertEqual(q.current, ids[2])
        XCTAssertEqual(q.upNext, [ids[3], ids[4]])
        XCTAssertNil(q.jump(to: ids[0]))
    }

    func testReorderUpNext() {
        var q = PlayQueue()
        q.play(ids)
        q.addToQueue(ids[4])
        let before = q.upNext
        q.moveUpNext(from: 3, to: 0)
        XCTAssertEqual(q.upNext, [before[3], before[0], before[1], before[2], before[4]])
        q.moveUpNext(from: 0, to: 5)
        XCTAssertEqual(q.upNext, [before[0], before[1], before[2], before[4], before[3]])
        q.moveUpNext(from: 9, to: 0)
        XCTAssertEqual(q.upNext.count, 5)
    }

    func testRepeat() {
        var q = PlayQueue()
        q.play([ids[0]])
        q.repeatMode = .one
        XCTAssertEqual(q.advance(ended: true), ids[0])
        q.repeatMode = .off
        XCTAssertNil(q.advance(ended: true))
        q.play([ids[0], ids[1]], startingAt: 1)
        q.repeatMode = .all
        XCTAssertEqual(q.advance(ended: true), ids[0])
    }
}

final class RecommenderTests: XCTestCase {
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func library() -> [Track] {
        let genres = ["rock", "rap", "house", "jazz"]
        return (0..<200).map { i in
            let g = i % 4
            return Track(title: "Song \(i)", artist: "Artist \(i % 40)", album: "Album \(i % 80)", genre: genres[g],
                         year: 1990 + g * 8, duration: 200,
                         sound: SoundProfile(energy: Double(g) / 4 + 0.1, brightness: Double((i / 4) % 5) / 5, pace: Double(g) / 4))
        }
    }

    func testSpotifyLoginPlaylistsNeverAffectPicks() {
        let tracks = library()
        let entries = tracks.suffix(20).map { PlaylistEntry(trackID: $0.id, reference: SongReference(title: $0.title, artist: $0.artist)) }
        let list = Playlist(name: "Liked", origin: .spotifyLogin, isLikedSongs: true, entries: entries)
        var a = SeededRandom(state: 1), b = SeededRandom(state: 1)
        let request = Recommender.Request(now: now, calendar: utc)
        XCTAssertEqual(Recommender(tracks: tracks, events: [], playlists: [list]).picks(request, using: &a),
                       Recommender(tracks: tracks, events: [], playlists: []).picks(request, using: &b))
    }

    func testSkipsSteerTheSession() {
        let tracks = library()
        let rap = tracks.filter { $0.genre == "rap" }.prefix(3)
        let events = rap.enumerated().map { PlayEvent(trackID: $1.id, date: now.addingTimeInterval(Double($0 - 4) * 30), heard: 0.05, skipped: true) }
        var r = SeededRandom(state: 2)
        let picks = Recommender(tracks: tracks, events: events, playlists: []).picks(.init(count: 20, now: now, calendar: utc), using: &r)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        XCTAssertLessThanOrEqual(picks.filter { byID[$0.trackID]?.genre == "rap" }.count, 1)
    }

    func testNoBackToBackArtistsNoRepeatsAndBlockedStaysOut() {
        let tracks = library()
        var r = SeededRandom(state: 3)
        let blocked = Set(tracks.prefix(50).map(\.id))
        let picks = Recommender(tracks: tracks, events: [], playlists: [], blocked: blocked)
            .picks(.init(count: 30, now: now, seeds: [tracks[100].id], calendar: utc), using: &r)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let artists = picks.map { byID[$0.trackID]!.artist }
        XCTAssertEqual(picks.count, 30)
        XCTAssertEqual(Set(picks.map(\.trackID)).count, 30)
        XCTAssertTrue(zip(artists, artists.dropFirst()).allSatisfy { $0 != $1 })
        XCTAssertTrue(blocked.isDisjoint(with: picks.map(\.trackID)))
    }

    /// A made-up listener with hidden tastes. The recommender only sees plays and skips.
    func testLearnsAHiddenTasteFarBetterThanShuffle() {
        let tracks = library()
        func enjoys(_ t: Track) -> Double {
            (t.genre == "house" ? 0.45 : t.genre == "jazz" ? 0.25 : 0.05) + (Int(t.artist.dropFirst(7))! % 3 == 0 ? 0.4 : 0)
        }
        func run(smart: Bool, seed: UInt64) -> Double {
            var random = SeededRandom(state: seed), events: [PlayEvent] = [], enjoyed = 0.0, counted = 0.0
            for day in 0..<30 {
                var time = now.addingTimeInterval(Double(day) * 86_400)
                for _ in 0..<4 {
                    let ids: [UUID]
                    if smart {
                        ids = Recommender(tracks: tracks, events: events, playlists: [])
                            .picks(.init(count: 5, now: time, calendar: utc), using: &random).map(\.trackID)
                    } else { ids = tracks.shuffled(using: &random).prefix(5).map(\.id) }
                    for id in ids {
                        let ok = Double.random(in: 0...1, using: &random) < enjoys(tracks.first { $0.id == id }!)
                        time += ok ? 200 : 15
                        events.append(PlayEvent(trackID: id, date: time, heard: ok ? 1 : 0.07, skipped: !ok))
                        if day >= 10 { counted += 1; enjoyed += ok ? 1 : 0 }
                    }
                }
            }
            return enjoyed / counted
        }
        let smart = (1...4).map { run(smart: true, seed: $0) }.reduce(0, +) / 4
        let shuffle = (1...4).map { run(smart: false, seed: $0) }.reduce(0, +) / 4
        print("finished songs: recommender \(smart), shuffle \(shuffle)")
        XCTAssertGreaterThan(smart, shuffle * 1.6)
    }
}

final class AppleLibrarySyncTests: XCTestCase {
    func song(_ name: String, catalog: String? = nil) -> Track { Track(title: name, artist: "A", album: "L", appleID: catalog, libraryID: "i." + name) }

    func testFirstSyncFillsLibraryPlaylistsAndLikes() {
        var sync = AppleLibrarySync(tracks: [], playlists: [Playlist(name: "Liked Songs", isLikedSongs: true)])
        sync.merge(songs: [song("1"), song("2")], playlists: [ApplePlaylist(id: "p1", name: "Gym", songs: [song("2"), song("3")]),
                                                              ApplePlaylist(id: "p2", name: "Favorite Songs", songs: [song("1")])])
        XCTAssertEqual(sync.tracks.map(\.title), ["1", "2", "3"])
        XCTAssertEqual(sync.playlists.map(\.name), ["Liked Songs", "Gym"])
        XCTAssertEqual(sync.playlists[0].entries.compactMap(\.trackID), [sync.tracks[0].id])
        XCTAssertEqual(sync.playlists[1].entries.count, 2)
    }

    func testSyncingAgainChangesNothing() {
        var sync = AppleLibrarySync(tracks: [], playlists: [Playlist(name: "Liked Songs", isLikedSongs: true)])
        let lists = [ApplePlaylist(id: "p1", name: "Gym", songs: [song("2"), song("2")]), ApplePlaylist(id: "p2", name: "Favorite Songs", songs: [song("1")])]
        sync.merge(songs: [song("1")], playlists: lists)
        let first = sync
        sync.merge(songs: [song("1")], playlists: lists)
        XCTAssertEqual(sync.tracks, first.tracks)
        XCTAssertEqual(sync.playlists.map { $0.entries.map(\.trackID) }, first.playlists.map { $0.entries.map(\.trackID) })
        XCTAssertEqual(Set(sync.playlists[1].entries.map(\.id)).count, 2)
    }

    func testKeepsWhatTheUserChangedHere() {
        var sync = AppleLibrarySync(tracks: [], playlists: [Playlist(name: "Liked Songs", isLikedSongs: true)])
        let lists = [ApplePlaylist(id: "p1", name: "Gym", songs: [song("1")]), ApplePlaylist(id: "p2", name: "Old", songs: [song("1")]),
                     ApplePlaylist(id: "p3", name: "Favorite Songs", songs: [song("1")])]
        sync.merge(songs: [song("1"), song("2")], playlists: lists)
        let extra = sync.tracks[1]
        sync.playlists[1].entries.append(PlaylistEntry(trackID: extra.id, reference: SongReference(title: "2", artist: "A"), addedHere: true))
        sync.playlists.removeAll { $0.name == "Old" }
        sync.playlists[0].entries = []
        sync.hidden = [AppleLibrarySync.playlistKey("p2"), AppleLibrarySync.likeKey(song("1"))!]
        sync.merge(songs: [song("1"), song("2")], playlists: lists)
        XCTAssertEqual(sync.playlists.map(\.name), ["Liked Songs", "Gym"])
        XCTAssertTrue(sync.playlists[0].entries.isEmpty)
        XCTAssertEqual(sync.playlists[1].entries.last?.trackID, extra.id)
    }

    func testJoinsSongsAlreadyFoundInTheCatalog() {
        let found = Track(title: "1", artist: "A", album: "L", appleID: "99")
        var sync = AppleLibrarySync(tracks: [found], playlists: [])
        sync.merge(songs: [song("1", catalog: "99")], playlists: [])
        XCTAssertEqual(sync.tracks.count, 1)
        XCTAssertEqual(sync.tracks[0].libraryID, "i.1")
    }

    /// Libraries saved by the first release have none of the new fields.
    func testReadsOldPlaylists() throws {
        let json = #"{"id":"6F1B0B0E-58C5-4C5A-9A55-0B8D3C1C1D11","name":"Old","origin":"local","isLikedSongs":false,"entries":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(Playlist.self, from: Data(json.utf8)).name, "Old")
    }
}

final class ExportifyTests: XCTestCase {
    func testReadsAFullExport() throws {
        let zip = Data(base64Encoded: "UEsDBBQAAAAAABQpl10vr/VhsAEAALABAAAJAAAAbGlrZWQuY3N277u/IlRyYWNrIFVSSSIsIlRyYWNrIE5hbWUiLCJBcnRpc3QgVVJJKHMpIiwiQXJ0aXN0IE5hbWUocykiLCJBbGJ1bSBVUkkiLCJBbGJ1bSBOYW1lIiwiQWxidW0gQXJ0aXN0IFVSSShzKSIsIkFsYnVtIEFydGlzdCBOYW1lKHMpIiwiQWxidW0gUmVsZWFzZSBEYXRlIiwiQWxidW0gSW1hZ2UgVVJMIiwiRGlzYyBOdW1iZXIiLCJUcmFjayBOdW1iZXIiLCJUcmFjayBEdXJhdGlvbiAobXMpIiwiVHJhY2sgUHJldmlldyBVUkwiLCJFeHBsaWNpdCIsIlBvcHVsYXJpdHkiLCJJU1JDIiwiQWRkZWQgQnkiLCJBZGRlZCBBdCIKInNwb3RpZnk6dHJhY2s6MSIsIlNheSAiIkhpIiIsIG5vdyIsInUiLCJBXCwgQiIsInUiLCJMMSIsInUiLCJBXCwgQiIsIjIwMjAiLCIiLCIxIiwiMSIsIjIwMDAwMCIsIiIsImZhbHNlIiwiNSIsIlVTQUJDMjQwMDAwMSIsIm1lIiwiMjAyMCIKUEsDBBQAAAAAABQpl10fS8GoIQAAACEAAAAQAAAAc2F2ZWRfYWxidW1zLmNzdiJBbGJ1bSBVUkkiLCJBbGJ1bSBOYW1lIgoieCIsInkiClBLAwQUAAAAAAAUKZdd6/CG75MBAACTAQAAFQAAAGxhdGVfbmlnaHRfZHJpdmVzLmNzdiJUcmFjayBVUkkiLCJUcmFjayBOYW1lIiwiQXJ0aXN0IFVSSShzKSIsIkFydGlzdCBOYW1lKHMpIiwiQWxidW0gVVJJIiwiQWxidW0gTmFtZSIsIkFsYnVtIEFydGlzdCBVUkkocykiLCJBbGJ1bSBBcnRpc3QgTmFtZShzKSIsIkFsYnVtIFJlbGVhc2UgRGF0ZSIsIkFsYnVtIEltYWdlIFVSTCIsIkRpc2MgTnVtYmVyIiwiVHJhY2sgTnVtYmVyIiwiVHJhY2sgRHVyYXRpb24gKG1zKSIsIlRyYWNrIFByZXZpZXcgVVJMIiwiRXhwbGljaXQiLCJQb3B1bGFyaXR5IiwiSVNSQyIsIkFkZGVkIEJ5IiwiQWRkZWQgQXQiCiJzcG90aWZ5OnRyYWNrOjEiLCJDYWbDqQpUd28iLCJ1IiwiQyIsInUiLCJMMiIsInUiLCJDIiwiMjAyMCIsIiIsIjEiLCIxIiwiMjAwMDAwIiwiIiwiZmFsc2UiLCI1IiwiIiwibWUiLCIyMDIwIgpQSwECFAMUAAAAAAAUKZddL6/1YbABAACwAQAACQAAAAAAAAAAAAAAgAEAAAAAbGlrZWQuY3N2UEsBAhQDFAAAAAAAFCmXXR9LwaghAAAAIQAAABAAAAAAAAAAAAAAAIAB1wEAAHNhdmVkX2FsYnVtcy5jc3ZQSwECFAMUAAAAAAAUKZdd6/CG75MBAACTAQAAFQAAAAAAAAAAAAAAgAEmAgAAbGF0ZV9uaWdodF9kcml2ZXMuY3N2UEsFBgAAAAADAAMAuAAAAOwDAAAAAA==")!
        XCTAssertEqual(try ExportifyFile.read(zip), [
            ImportedPlaylist(name: "Liked Songs", isLikedSongs: true, songs: [
                SongReference(title: "Say \"Hi\", now", artist: "A, B", album: "L1", duration: 200, isrc: "USABC2400001")]),
            ImportedPlaylist(name: "Late Night Drives", songs: [SongReference(title: "Caf\u{e9}\nTwo", artist: "C", album: "L2", duration: 200)]),
        ])
    }

    func testRejectsDamagedFiles() {
        XCTAssertThrowsError(try ExportifyFile.read(Data("hello".utf8)))
        XCTAssertThrowsError(try ExportifyFile.read(Data(repeating: 0, count: 100)))
    }
}

final class LogTextTests: XCTestCase {
    func testRemovesPrivateDetails() {
        let line = LogText.clean("Error Domain=ICErrorDomain Code=-8200 url: https://api.example.com/v1/search?term=x&code=abc, user a.b@mail.com token=abc123 id 1234567890 \(String(repeating: "aB3", count: 20)).sig")
        XCTAssertEqual(line, "Error Domain=ICErrorDomain Code=-8200 url: https://api.example.com/v1/search?[cut] user [email] token=[cut] id [number] [long]")
    }
}

final class LikedSongsTests: XCTestCase {
    func testMergeKeepsFoundSongsAndOwnLikes() {
        let a = SongReference(title: "A", artist: "X"), b = SongReference(title: "B", artist: "X"), mine = SongReference(title: "Mine", artist: "X")
        let id = UUID()
        var liked = Playlist(name: "Liked Songs", isLikedSongs: true, entries: [PlaylistEntry(trackID: UUID(), reference: mine), PlaylistEntry(trackID: id, reference: a)])
        liked.merge([PlaylistEntry(reference: b), PlaylistEntry(reference: a)])
        XCTAssertEqual(liked.entries.map(\.reference), [mine, b, a])
        XCTAssertEqual(liked.entries[2].trackID, id)
        XCTAssertEqual(liked.summary, "3 songs, 1 waiting")
        liked.entries[1].notFound = true
        XCTAssertEqual(liked.summary, "3 songs, 1 not found")
    }
}

final class QueueDiffTests: XCTestCase {
    func testKeepsWhatStaysTheSame() {
        XCTAssertNil(QueueDiff.keep(existing: [1, 2, 3], wanted: [1, 2, 3]))
        XCTAssertEqual(QueueDiff.keep(existing: [1, 2, 3], wanted: [3, 1, 2]), 0)
        XCTAssertEqual(QueueDiff.keep(existing: [1, 2, 3], wanted: [1, 9, 2, 3]), 1)
        XCTAssertEqual(QueueDiff.keep(existing: [1, 2], wanted: [1, 2, 3]), 2)
        XCTAssertEqual(QueueDiff.keep(existing: [1, 2, 3], wanted: []), 0)
        XCTAssertNil(QueueDiff.keep(existing: Array(1...30), wanted: Array(1...60)))
        XCTAssertNil(QueueDiff.keep(existing: [Int](), wanted: []))
    }

    func testReachesAListByAddingOnly() {
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2, 3], wanted: [1, 2, 3]), .none)
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2], wanted: [1, 2, 3, 4]), .add(2, atEnd: true))
        XCTAssertEqual(QueueDiff.addition(existing: [], wanted: [1, 2]), .add(2, atEnd: true))
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2, 3], wanted: [9, 1, 2, 3]), .add(1, atEnd: false))
        XCTAssertEqual(QueueDiff.addition(existing: Array(1...60), wanted: [99] + Array(1...59)), .add(1, atEnd: false))
        XCTAssertEqual(QueueDiff.addition(existing: Array(1...60), wanted: Array(1...60)), .none)
        XCTAssertEqual(QueueDiff.addition(existing: Array(1...61), wanted: Array(1...60)), .none)
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2, 3], wanted: [3, 1, 2]), .rebuild)
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2, 3], wanted: [1, 2]), .rebuild)
        XCTAssertEqual(QueueDiff.addition(existing: [1, 2, 3], wanted: []), .rebuild)
        XCTAssertEqual(QueueDiff.addition(existing: [Int](), wanted: []), .none)
    }
}

final class LyricsTests: XCTestCase {
    func testReadsTimedLines() throws {
        let lyrics = try XCTUnwrap(Lyrics(lrc: "[ar:Someone]\n[00:10.50] One\n[00:20.00][00:05.00]Again\n[00:12]\n"))
        XCTAssertEqual(lyrics.lines.map(\.text), ["Again", "One", "", "Again"])
        XCTAssertEqual(lyrics.lines.map { $0.time! }, [5, 10.5, 12, 20])
        XCTAssertNil(lyrics.index(at: 4.9))
        XCTAssertEqual(lyrics.index(at: 11), 1)
        XCTAssertEqual(lyrics.index(at: 500), 3)
        XCTAssertEqual(Lyrics(lrc: "[offset:+1000]\n[00:10.00]A")?.lines.first?.time, 9)
        XCTAssertNil(Lyrics(lrc: "[Chorus]\nJust words"))
    }

    func testPicksTheSameRecording() throws {
        let data = Data("""
        [{"artistName":"Other","duration":200,"syncedLyrics":"[00:01.00]wrong"},{"artistName":"Mira Vale","duration":260,"syncedLyrics":"[00:01.00]live"},
         {"artistName":"Mira Vale","duration":201,"plainLyrics":"plain"},{"artistName":"mira vale","duration":199,"plainLyrics":"x","syncedLyrics":"[00:01.00]right"}]
        """.utf8)
        let records = try JSONDecoder().decode([LyricsRecord].self, from: data)
        XCTAssertEqual(LyricsRecord.best(records, artist: "Mira Vale & Guest", duration: 200)?.lines.first?.text, "right")
        XCTAssertNil(LyricsRecord.best(records, artist: "Nobody", duration: 200))
    }
}

final class ListeningTests: XCTestCase {
    private let day = 86_400.0

    private func listens(_ title: String, _ artist: String, _ count: Int, from end: Date, everyDays: Double = 1, seconds: Double = 180) -> [ImportedListen] {
        (0..<count).map { ImportedListen(song: .init(title: title, artist: artist), date: end.addingTimeInterval(-Double($0) * everyDays * day), secondsPlayed: seconds) }
    }

    func testReadsBothHistoryFilesOnceAndInTheRightTime() throws {
        let long = Data(#"[{"ts":"2024-02-29T23:59:58Z","ms_played":200000,"master_metadata_track_name":"A","master_metadata_album_artist_name":"X","master_metadata_album_album_name":"Z","skipped":false},{"ts":"2024-03-01T00:00:00Z","ms_played":1,"master_metadata_track_name":null,"master_metadata_album_artist_name":null}]"#.utf8)
        let short = Data(#"[{"endTime":"2023-01-01 10:05","artistName":"X","trackName":"B","msPlayed":30000}]"#.utf8)
        let found = try SpotifyDataFile.listens(in: [long, short, long]) { $0 }
        XCTAssertEqual(found.count, 2)
        let format = ISO8601DateFormatter()
        XCTAssertEqual(found[0].date, format.date(from: "2024-02-29T23:59:58Z"))
        XCTAssertEqual(found[1].date, format.date(from: "2023-01-01T10:05:00Z"))
        XCTAssertThrowsError(try SpotifyDataFile.listens(in: [Data("{}".utf8)]) { $0 })
    }

    func testSumsUpPeriods() {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let profile = ListeningProfile(listens: listens("Old", "X", 200, from: end.addingTimeInterval(-300 * day)) + listens("New", "Y", 20, from: end)
            + listens("Skipped", "Y", 5, from: end, seconds: 4))
        XCTAssertEqual(profile.lifetime.songs.map(\.title), ["Old", "New"])
        XCTAssertEqual(profile.month.songs.map(\.title), ["New"])
        XCTAssertEqual(profile.month.plays, 20)
        XCTAssertEqual(profile.month.seconds, 20 * 180 + 5 * 4)
        XCTAssertEqual(profile.lifetime.artists.first?.name, "X")
        // Something played a lot this month means more than an old favorite.
        XCTAssertEqual(profile.favorites(1).first?.title, "New")
        let both = profile.adding(ListeningProfile(listens: listens("New", "Y", 3, from: end), now: end))
        XCTAssertEqual(both.month.songs.first?.plays, 23)
    }

    func testReadsStatsFm() throws {
        let data = Data(#"{"items":[{"position":1,"streams":42,"playedMs":7560000,"indicator":"SAME","track":{"id":1,"name":"Song","durationMs":180000,"explicit":false,"artists":[{"id":2,"name":"X"}],"albums":[{"id":3,"name":"LP"}],"externalIds":{"spotify":["a"],"appleMusic":["99"]}}},{"position":2,"streams":null,"track":{"id":5,"name":"Other","artists":[{"name":"Y"}],"externalIds":{}}}]}"#.utf8)
        let rows = try StatsFm.songs(data, .month)
        XCTAssertEqual(rows[0].item, .init(title: "Song", artist: "X", album: "LP", plays: 42, seconds: 7560, duration: 180, appleID: "99"))
        XCTAssertTrue(rows[0].hasCount)
        XCTAssertFalse(rows[1].hasCount)
        XCTAssertEqual(try StatsFm.totals(Data(#"{"items":{"count":10,"durationMs":60000}}"#.utf8)).seconds, 60)
        XCTAssertEqual(StatsFm.username(in: " https://stats.fm/user/some.name?x=1 "), "some.name")
        XCTAssertEqual(StatsFm.username(in: "@name"), "name")
        XCTAssertNil(StatsFm.username(in: "two words"))
    }

    /// Everything is liked, as after an import. Only the plays tell the favorites apart.
    func testMixLeadsWithWhatIsReallyPlayed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tracks = (0..<400).map { Track(title: "Song \($0)", artist: "Artist \($0 % 50)", album: "Album \($0)", genre: $0 % 50 < 10 ? "rap" : "pop", duration: 200) }
        let loved = Set(0..<10)
        let history = tracks.enumerated().filter { loved.contains($0.offset % 50) }.flatMap { listens($0.element.title, $0.element.artist, 10, from: now, everyDays: 2) }
            + tracks.enumerated().filter { !loved.contains($0.offset % 50) }.prefix(50).flatMap { listens($0.element.title, $0.element.artist, 1, from: now) }
        let liked = Playlist(name: "Liked Songs", isLikedSongs: true, entries: tracks.map { PlaylistEntry(trackID: $0.id, reference: .init(title: $0.title, artist: $0.artist)) })
        let taste = Taste(profile: ListeningProfile(listens: history), tracks: tracks)
        var random = SeededRandom(state: 7)
        let index = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { ($1.id, $0) })
        func hits(_ taste: Taste?) -> Int {
            Recommender(tracks: tracks, events: [], playlists: [liked], taste: taste).picks(.init(count: 25, now: now), using: &random)
                .filter { loved.contains(index[$0.trackID]! % 50) }.count
        }
        XCTAssertGreaterThanOrEqual(hits(taste), 23)
        XCTAssertLessThan(hits(nil), 15)
    }

    func testShelfKeepsEachSongOnce() throws {
        let songs = ["a", "b", "c"].map { MusicShare.Song(id: UUID(), title: $0, artist: "X", duration: 100, appleID: $0, artwork: nil) }
        var shelf = MusicShare.Shelf(liked: [songs[0].id])
        shelf.add(id: "1", name: "One", kind: .playlist, songs: [songs[0], songs[1]])
        shelf.add(id: "2", name: "Two", kind: .playlist, songs: [songs[1], songs[2]])
        shelf.add(id: "3", name: "Empty", kind: .playlist, songs: [])
        XCTAssertEqual(shelf.songs.count, 3)
        XCTAssertEqual(shelf.lists.count, 2)
        let back = try JSONDecoder().decode(MusicShare.Shelf.self, from: JSONEncoder().encode(shelf))
        XCTAssertEqual(back, shelf)
        XCTAssertEqual(back.songs(in: back.lists[1]).map(\.title), ["b", "c"])
    }

    func testSessionKeepsUpWithMusicThatWentOn() {
        let start = Date(timeIntervalSince1970: 1_000)
        let songs = ["a", "b"].map { MusicShare.Song(id: UUID(), title: $0, artist: "X", duration: 100, appleID: $0, artwork: nil) }
        var session = MusicShare.Session(side: .redline, savedAt: start, isPlaying: true, position: 50, songs: songs)
        XCTAssertEqual(session.place(at: start.addingTimeInterval(60))?.index, 1)
        XCTAssertEqual(session.place(at: start.addingTimeInterval(60))?.position, 10)
        XCTAssertNil(session.place(at: start.addingTimeInterval(900)))
        session.isPlaying = false
        XCTAssertEqual(session.place(at: start.addingTimeInterval(900))?.position, 50)
    }

    func testMarkingShuffledKeepsTheOrder() {
        let ids = (0..<5).map { _ in UUID() }
        var queue = PlayQueue()
        queue.play(ids)
        queue.markShuffled()
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.upNext, Array(ids.dropFirst()))
    }

    func testOutputDeviceNamesAndIcons() {
        func icon(_ connection: OutputDevice.Connection, _ name: String) -> String { OutputDevice(connection, reported: name).icon }
        XCTAssertEqual(OutputDevice(.builtIn, reported: "Speaker").name, "iPhone")
        XCTAssertTrue(OutputDevice(.builtIn, reported: "Speaker").isThisPhone)
        XCTAssertEqual(icon(.bluetooth, "Sam's AirPods Pro"), "airpods.pro")
        XCTAssertEqual(icon(.bluetooth, "AirPods Max"), "airpods.max")
        XCTAssertEqual(icon(.bluetooth, "BMW 12345"), "car.fill")
        XCTAssertEqual(icon(.usb, "BMW"), "car.fill")
        XCTAssertEqual(icon(.car, "CarPlay"), "car.fill")
        XCTAssertEqual(icon(.bluetooth, "Carl's Speaker"), "hifispeaker.fill")
        XCTAssertEqual(icon(.usb, "DAC"), "cable.connector")
        XCTAssertEqual(icon(.airPlay, "Kitchen HomePod"), "homepod.fill")
        XCTAssertEqual(OutputDevice(.bluetooth, reported: " ").name, "Bluetooth")
    }

    func testLedgerKeepsKnowingRenamedSongs() {
        let tracks = (0..<4).map { _ in UUID() }
        func entry(_ id: String, _ n: Int) -> PlayerLedger.Entry { .init(id: id, song: "s\(n)", title: "Song \(n)", artist: "Artist \(n)") }
        var ledger = PlayerLedger((0..<3).map { (entry("a\($0)", $0), tracks[$0]) })
        // The player renamed its entries, then one song was added.
        ledger.update(to: [entry("b0", 0), entry("b1", 1), .init(id: "b2", title: "Song 2", artist: "Artist 2 - Album"), entry("new", 3)],
                      added: [(entry("new", 3), tracks[3])], current: tracks[0])
        XCTAssertEqual(ledger.held.map(\.track), tracks)
        XCTAssertEqual(ledger.track(of: .init(id: "b2")), tracks[2])
        XCTAssertEqual(ledger.track(of: .init(id: "c1", title: "song 1", artist: "Artist 1")), tracks[1])
        // An id that now stands for another song is not believed.
        XCTAssertEqual(ledger.track(of: entry("b0", 3)), tracks[3])
        XCTAssertNil(ledger.track(of: .init(id: "x", title: "Song 1", artist: "Someone else")))
        XCTAssertNil(ledger.track(of: .init(id: "x")))
    }

    func testQueueFollowsThePlayer() {
        let ids = (0..<4).map { _ in UUID() }
        var queue = PlayQueue()
        queue.play(ids)
        XCTAssertEqual(queue.follow(to: ids[2]), [ids[0], ids[1]])
        XCTAssertNil(queue.follow(to: ids[0]))
        XCTAssertEqual(queue.current, ids[0])
        let other = UUID()
        XCTAssertNil(queue.follow(to: other))
        XCTAssertEqual(queue.current, other)
        XCTAssertEqual(queue.history, [ids[0]])
        XCTAssertEqual(queue.upNext, Array(ids.dropFirst()))
    }

    // MARK: Shuffle

    private func songs(_ count: Int, artists: Int) -> [Track] {
        (0..<count).map { Track(title: "Song \($0)", artist: "Artist \($0 % artists)", appleID: "\($0)") }
    }

    func testShuffleIsDifferentEachTimeAndSpreadsArtists() {
        let list = songs(60, artists: 10).sorted { $0.artist < $1.artist }
        let recommender = Recommender(tracks: list, events: [], playlists: [])
        var random = SeededRandom(state: 5)
        let first = recommender.shuffled(list.map(\.id), using: &random), second = recommender.shuffled(list.map(\.id), using: &random)
        XCTAssertEqual(Set(first), Set(list.map(\.id)))
        XCTAssertEqual(first.count, 60)
        XCTAssertLessThan(zip(first, second).filter { $0 == $1 }.count, 8)
        let artist = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.artist) })
        // The very end can run out of other artists.
        for index in 1..<45 { XCTAssertNotEqual(artist[first[index]], artist[first[index - 1]]) }
    }

    func testShuffleHoldsBackWhatWasJustHeardAndLeansToFavorites() {
        let list = songs(40, artists: 40), now = Date()
        var events = list.prefix(10).map { PlayEvent(trackID: $0.id, date: now.addingTimeInterval(-1800), heard: 1, skipped: false) }
        for day in 3..<13 {
            events.append(PlayEvent(trackID: list[20].id, date: now.addingTimeInterval(Double(-day) * 86_400), heard: 1, skipped: false))
            events.append(PlayEvent(trackID: list[21].id, date: now.addingTimeInterval(Double(-day) * 86_400), heard: 0.05, skipped: true))
        }
        let recommender = Recommender(tracks: list, events: events, playlists: [])
        var random = SeededRandom(state: 9), loved = 0, skipped = 0
        for _ in 0..<300 {
            let order = recommender.shuffled(list.map(\.id), now: now, using: &random)
            XCTAssertEqual(Set(order.suffix(10)), Set(list.prefix(10).map(\.id)))
            loved += order.firstIndex(of: list[20].id)!
            skipped += order.firstIndex(of: list[21].id)!
        }
        XCTAssertLessThan(loved, skipped)
        // Still a shuffle: a favorite is not simply first.
        XCTAssertGreaterThan(loved / 300, 5)
    }

    func testShuffleSkipsSecondCopies() {
        let a = Track(title: "Same", artist: "A"), b = Track(title: "same", artist: "A feat. B"), c = Track(title: "Other", artist: "C")
        XCTAssertEqual(Recommender(tracks: [a, b, c], events: [], playlists: []).shuffled([a.id, b.id, c.id]).count, 2)
    }

    func testSmartShuffleMixesInAndLeavesCleanly() {
        let ids = (0..<10).map { _ in UUID() }, new = (0..<3).map { _ in UUID() }
        var queue = PlayQueue()
        queue.setShuffle(true)
        queue.play(ids)
        let next = queue.upNext[0]
        queue.mixIn(new)
        XCTAssertEqual(queue.upNext[0], next)
        XCTAssertEqual([2, 6].map { queue.upNext[$0] }, Array(new.prefix(2)))
        XCTAssertEqual(queue.suggested.count, 2 + (queue.upNext.contains(new[2]) ? 1 : 0))
        for _ in 0..<3 { queue.advance() }
        XCTAssertEqual(queue.current, new[0])
        queue.setShuffle(false)
        XCTAssertTrue(Set(queue.upNext).isDisjoint(with: new))
        XCTAssertEqual(queue.upNext, Array(ids[(ids.firstIndex(of: queue.history.last!)! + 1)...]))
    }

    func testTurningShuffleOnLeavesOutWhatWasHeard() {
        let ids = (0..<8).map { _ in UUID() }
        var queue = PlayQueue()
        queue.play(ids, startingAt: 3)
        queue.advance()
        queue.setShuffle(true)
        XCTAssertEqual(Set(queue.upNext), Set(ids).subtracting([ids[3], ids[4]]))
    }

    func testArtistNamesAreToldApart() {
        XCTAssertEqual(ArtistNames.split("A, B feat. C"), ["A", "B", "C"])
        XCTAssertEqual(ArtistNames.split("Tyler, The Creator"), ["Tyler, The Creator"])
        XCTAssertEqual(ArtistNames.split("Hall & Oates"), ["Hall & Oates"])
        XCTAssertEqual(ArtistNames.split("A", title: "Song (feat. B & C) [Remix]"), ["A", "B", "C"])
        XCTAssertEqual(ArtistNames.split("Daft Punk"), ["Daft Punk"])
        let finder = ArtistNames.Finder("Samson")
        XCTAssertFalse(finder.isOn(Track(title: "The Sixth Sense", artist: "The Real Samson")))
        XCTAssertTrue(finder.isOn(Track(title: "One", artist: "Mira & SAMSON")))
        XCTAssertTrue(finder.isOn(Track(title: "Two (feat. Samson)", artist: "Mira")))
        XCTAssertFalse(finder.isOn(Track(title: "Samson", artist: "Mira")))
        XCTAssertTrue(ArtistNames.Finder("Beyoncé").isOn(Track(title: "X", artist: "Jay, Beyonce")))
    }

    func testSavedSongsNameTheirPlaylists() {
        let single = Track(title: "One", artist: "A"), album = Track(title: "One", artist: "A"), loose = Track(title: "Two", artist: "B feat. A")
        let heard = Track(title: "Three", artist: "A", inLibrary: false), other = Track(title: "Four", artist: "B")
        func list(_ name: String, _ tracks: [Track]) -> Playlist {
            var list = Playlist(name: name)
            list.entries = tracks.map { PlaylistEntry(trackID: $0.id, reference: SongReference(title: $0.title, artist: $0.artist)) }
            return list
        }
        let found = SavedSong.by("a", tracks: [single, album, loose, heard, other], playlists: [list("Drive", [album, album]), list("Gym", [single, other])])
        XCTAssertEqual(found.map(\.track.title), ["One", "Two"])
        XCTAssertEqual(found[0].lists, ["Gym", "Drive"])
        XCTAssertEqual(found[1].lists, [])
    }

    func testSuggestionsAreNewAndVaried() {
        let library = [Track(title: "Known", artist: "A", appleID: "1")], heard = [Track(title: "Tried", artist: "B", appleID: "2")]
        let found = [Track(title: "Known", artist: "A", appleID: "9"), Track(title: "Tried", artist: "B", appleID: "2"),
                     Track(title: "Fresh 1", artist: "A", appleID: "3"), Track(title: "Fresh 2", artist: "A", appleID: "4"),
                     Track(title: "Fresh 3", artist: "C", appleID: "5"), Track(title: "Fresh 3", artist: "C", appleID: "6")]
        let fresh = Suggestions.fresh(found, library: library, heard: heard)
        XCTAssertEqual(fresh.map(\.appleID), ["3", "4", "5"])
        XCTAssertEqual(Suggestions.choose(from: fresh, knownArtists: ["a"], count: 5).map(\.appleID), ["5", "3"])
    }
}

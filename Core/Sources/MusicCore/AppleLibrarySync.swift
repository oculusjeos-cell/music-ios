import Foundation

public struct ApplePlaylist: Equatable, Sendable {
    public var id: String
    public var name: String
    public var songs: [Track]

    public init(id: String, name: String, songs: [Track]) {
        self.id = id
        self.name = name
        self.songs = songs
    }

    /// Apple keeps liked songs in a playlist with this name. Its Spotify transfer puts liked songs there too.
    var isFavorites: Bool { name.caseInsensitiveCompare("Favorite Songs") == .orderedSame || name.caseInsensitiveCompare("Favourite Songs") == .orderedSame }
}

/// Brings the user's Apple Music library in, as often as needed, without undoing what they changed in this app.
public struct AppleLibrarySync {
    public var tracks: [Track]
    public var playlists: [Playlist]
    /// Things the user removed here, so the next sync doesn't bring them back.
    public var hidden: Set<String>

    public init(tracks: [Track], playlists: [Playlist], hidden: Set<String> = []) {
        self.tracks = tracks
        self.playlists = playlists
        self.hidden = hidden
    }

    public static func songKey(_ track: Track) -> String? { (track.libraryID ?? track.appleID).map { "song:" + $0 } }
    public static func likeKey(_ track: Track) -> String? { (track.libraryID ?? track.appleID).map { "like:" + $0 } }
    public static func playlistKey(_ id: String) -> String { "playlist:" + id }

    public mutating func merge(songs: [Track], playlists found: [ApplePlaylist]) {
        var byLibraryID: [String: Int] = [:], byCatalogID: [String: Int] = [:], byName: [String: Int] = [:]
        for (index, track) in tracks.enumerated() {
            if let id = track.libraryID { byLibraryID[id] = index }
            if let id = track.appleID { byCatalogID[id] = index }
            if track.localFile == nil { byName[Self.nameKey(track)] = index }
        }

        /// The stored copy of an Apple Music song, added if it is new.
        func store(_ song: Track, tracks: inout [Track]) -> UUID? {
            if let key = Self.songKey(song), hidden.contains(key) { return nil }
            let known = song.libraryID.flatMap { byLibraryID[$0] } ?? song.appleID.flatMap { byCatalogID[$0] } ?? byName[Self.nameKey(song)]
            let index: Int
            if let known {
                index = known
                tracks[index].libraryID = song.libraryID ?? tracks[index].libraryID
                tracks[index].appleID = tracks[index].appleID ?? song.appleID
                tracks[index].inLibrary = true
            } else {
                index = tracks.count
                tracks.append(song)
            }
            if let id = tracks[index].libraryID { byLibraryID[id] = index }
            if let id = tracks[index].appleID { byCatalogID[id] = index }
            byName[Self.nameKey(tracks[index])] = index
            return tracks[index].id
        }

        for song in songs { _ = store(song, tracks: &tracks) }

        for list in found {
            let entries = list.songs.compactMap { song in
                store(song, tracks: &tracks).map { id in
                    PlaylistEntry(trackID: id, reference: SongReference(title: song.title, artist: song.artist, album: song.album, duration: song.duration))
                }
            }
            if list.isFavorites, let liked = playlists.firstIndex(where: { $0.isLikedSongs && $0.origin == .local }) {
                let here = Set(playlists[liked].entries.compactMap(\.trackID))
                let unliked = Set(list.songs.compactMap { song in Self.likeKey(song).flatMap { hidden.contains($0) ? store(song, tracks: &tracks) : nil } })
                playlists[liked].entries += entries.filter { !here.contains($0.trackID!) && !unliked.contains($0.trackID!) }
            } else if hidden.contains(Self.playlistKey(list.id)) {
                continue
            } else if let index = playlists.firstIndex(where: { $0.appleID == list.id }) {
                // Songs added in this app stay at the end.
                let old = Dictionary(playlists[index].entries.compactMap { entry in entry.trackID.map { ($0, entry) } }, uniquingKeysWith: { a, _ in a })
                let added = playlists[index].entries.filter { $0.addedHere == true }
                let kept = entries.map { entry in old[entry.trackID!].map { $0.addedHere == true ? entry : $0 } ?? entry }
                let present = Set(kept.compactMap(\.trackID))
                playlists[index].name = list.name
                playlists[index].entries = Self.uniqueIDs(kept) + added.filter { $0.trackID.map { !present.contains($0) } ?? true }
            } else if !entries.isEmpty {
                playlists.append(Playlist(name: list.name, origin: .appleMusic, appleID: list.id, entries: entries))
            }
        }
    }

    /// A song can be in a playlist twice, but each row needs its own id.
    private static func uniqueIDs(_ entries: [PlaylistEntry]) -> [PlaylistEntry] {
        var seen = Set<UUID>()
        return entries.map { entry in
            seen.insert(entry.id).inserted ? entry : PlaylistEntry(trackID: entry.trackID, reference: entry.reference)
        }
    }

    private static func nameKey(_ track: Track) -> String { "\(track.title)|\(track.artist)|\(track.album)".lowercased() }
}

import Foundation

public struct ImportedPlaylist: Equatable, Sendable {
    public var name: String
    public var isLikedSongs: Bool
    public var songs: [SongReference]

    public init(name: String, isLikedSongs: Bool = false, songs: [SongReference]) {
        self.name = name
        self.isLikedSongs = isLikedSongs
        self.songs = songs
    }
}

public struct ImportedListen: Equatable, Sendable {
    public var song: SongReference
    public var date: Date
    public var secondsPlayed: TimeInterval
    public var skipped: Bool?
}

/// Reads the JSON files in the "Download your data" package from Spotify's privacy page.
public enum SpotifyDataFile {
    public enum Content: Equatable, Sendable {
        case playlists([ImportedPlaylist])
        case history([ImportedListen])
    }

    public enum Failure: Error { case notASpotifyFile }

    public static func read(_ data: Data) throws -> Content {
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(PlaylistFile.self, from: data) {
            return .playlists(file.playlists.map { list in
                ImportedPlaylist(name: list.name, songs: list.items.compactMap { item in
                    item.track.map { SongReference(title: $0.trackName, artist: $0.artistName, album: $0.albumName ?? "") }
                })
            })
        }
        if let file = try? decoder.decode(LibraryFile.self, from: data) {
            return .playlists([ImportedPlaylist(name: "Liked Songs", isLikedSongs: true, songs: file.tracks.map {
                SongReference(title: $0.track, artist: $0.artist, album: $0.album ?? "")
            })])
        }
        if let rows = try? decoder.decode([HistoryRow].self, from: data) {
            let listens = rows.compactMap(\.listen)
            if !listens.isEmpty || rows.isEmpty { return .history(listens) }
        }
        throw Failure.notASpotifyFile
    }

    private struct PlaylistFile: Decodable {
        struct List: Decodable { let name: String; let items: [Item] }
        struct Item: Decodable { let track: Song? }
        struct Song: Decodable { let trackName: String; let artistName: String; let albumName: String? }
        let playlists: [List]
    }

    private struct LibraryFile: Decodable {
        struct Song: Decodable { let artist: String; let album: String?; let track: String }
        let tracks: [Song]
    }

    /// Covers both the one-year history and the extended lifetime history.
    private struct HistoryRow: Decodable {
        let endTime: String?
        let artistName: String?
        let trackName: String?
        let msPlayed: Double?
        let ts: String?
        let ms_played: Double?
        let master_metadata_track_name: String?
        let master_metadata_album_artist_name: String?
        let master_metadata_album_album_name: String?
        let skipped: Bool?

        var listen: ImportedListen? {
            guard let title = trackName ?? master_metadata_track_name,
                  let artist = artistName ?? master_metadata_album_artist_name,
                  let played = msPlayed ?? ms_played,
                  let date = ts.flatMap(Self.parseLong) ?? endTime.flatMap(Self.parseShort) else { return nil }
            return ImportedListen(song: SongReference(title: title, artist: artist, album: master_metadata_album_album_name ?? ""),
                                  date: date, secondsPlayed: played / 1000, skipped: skipped)
        }

        private static func parseLong(_ text: String) -> Date? { ISO8601DateFormatter().date(from: text) }

        private static func parseShort(_ text: String) -> Date? {
            parseLong(text.replacingOccurrences(of: " ", with: "T") + ":00Z")
        }
    }
}

/// Response shapes of the Spotify Web API (February 2026 version).
public enum SpotifyAPI {
    public struct Page<Item: Decodable>: Decodable {
        public let items: [Item]
        public let next: URL?
    }

    public struct PlaylistSummary: Decodable {
        public let id: String
        public let name: String
    }

    public struct SavedTrack: Decodable { public let track: Song? }

    /// Playlist rows can also hold podcast episodes, which have no artists. Those decode to nil.
    public struct PlaylistItem: Decodable {
        public let song: Song?
        private enum Keys: String, CodingKey { case item }
        public init(from decoder: Decoder) throws {
            song = try? decoder.container(keyedBy: Keys.self).decode(Song.self, forKey: .item)
        }
    }

    public struct Song: Decodable {
        struct Artist: Decodable { let name: String }
        struct Album: Decodable { let name: String }
        let name: String
        let artists: [Artist]
        let album: Album?
        let duration_ms: Double?
        let external_ids: [String: String]?

        public var reference: SongReference {
            SongReference(title: name, artist: artists.map(\.name).joined(separator: ", "), album: album?.name ?? "",
                          duration: duration_ms.map { $0 / 1000 }, isrc: external_ids?["isrc"])
        }
    }
}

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

    public init(song: SongReference, date: Date, secondsPlayed: TimeInterval, skipped: Bool? = nil) {
        self.song = song
        self.date = date
        self.secondsPlayed = secondsPlayed
        self.skipped = skipped
    }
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

    /// Every listen in the package, which arrives as a zip, or in single files taken out of it.
    public static func listens(in files: [Data], inflate: (Data) throws -> Data) throws -> [ImportedListen] {
        var listens: [ImportedListen] = [], understood = false
        for file in files {
            let parts = file.starts(with: [0x50, 0x4B])
                ? try Zip.files(in: file, inflate: inflate) { $0.range(of: #"(Streaming_History_Audio|StreamingHistory|endsong)[^/]*\.json$"#, options: .regularExpression) != nil }.map(\.data)
                : [file]
            for part in parts {
                guard let rows = try? JSONDecoder().decode([HistoryRow].self, from: part) else { continue }
                understood = true
                listens += rows.compactMap(\.listen)
            }
        }
        guard understood, !listens.isEmpty else { throw Failure.notASpotifyFile }
        // The yearly and the lifetime package overlap, and so can files picked twice.
        var seen = Set<String>()
        return listens.filter { seen.insert("\(Int($0.date.timeIntervalSince1970 / 60))|\($0.song.title)|\(Int($0.secondsPlayed))").inserted }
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

        /// "2024-05-01T18:22:07Z". Read by hand, because a lifetime holds far too many for a date formatter.
        private static func parseLong(_ text: String) -> Date? {
            let numbers = text.split { !$0.isNumber }.compactMap { Int($0) }
            guard numbers.count >= 6, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]) else { return nil }
            // Days since 1970 in the Gregorian calendar, counting years from March so leap days come last.
            let year = numbers[1] > 2 ? numbers[0] : numbers[0] - 1, era = year / 400, yearOfEra = year - era * 400
            let dayOfYear = (153 * (numbers[1] + (numbers[1] > 2 ? -3 : 9)) + 2) / 5 + numbers[2] - 1
            let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
            return Date(timeIntervalSince1970: Double(days * 86_400 + numbers[3] * 3600 + numbers[4] * 60 + numbers[5]))
        }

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

import Foundation

/// How good a song's audio is, best last.
public enum AudioQuality: Int, Codable, Comparable, Sendable {
    case lossy, lossless, hiRes
    public static func < (a: AudioQuality, b: AudioQuality) -> Bool { a.rawValue < b.rawValue }
}

/// A song from any source: a file on the phone, Apple Music, or both.
public struct Track: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var artist: String
    public var album: String
    public var genre: String?
    public var year: Int?
    public var trackNumber: Int?
    public var duration: TimeInterval
    /// File name inside the app's Songs folder.
    public var localFile: String?
    /// Apple Music catalog id.
    public var appleID: String?
    /// The song's id in the user's own Apple Music library.
    public var libraryID: String?
    /// True when Apple's Music app holds a download of this song.
    public var isAppleDownload: Bool
    public var artworkURL: URL?
    public var quality: AudioQuality?
    /// False for songs the app found while looking for new music. They become part of the library when saved.
    public var inLibrary: Bool
    public var addedAt: Date
    public var sound: SoundProfile?

    public init(id: UUID = UUID(), title: String, artist: String, album: String = "", genre: String? = nil,
                year: Int? = nil, trackNumber: Int? = nil, duration: TimeInterval = 0, localFile: String? = nil,
                appleID: String? = nil, libraryID: String? = nil, isAppleDownload: Bool = false, artworkURL: URL? = nil, quality: AudioQuality? = nil,
                inLibrary: Bool = true, addedAt: Date = Date(), sound: SoundProfile? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.duration = duration
        self.localFile = localFile
        self.appleID = appleID
        self.libraryID = libraryID
        self.isAppleDownload = isAppleDownload
        self.artworkURL = artworkURL
        self.quality = quality
        self.inLibrary = inLibrary
        self.addedAt = addedAt
        self.sound = sound
    }

    public var isOnAppleMusic: Bool { appleID != nil || libraryID != nil }
    public var isOffline: Bool { localFile != nil || isAppleDownload }
}

/// What a song sounds like, measured on the phone from the audio itself. Every value is 0...1.
public struct SoundProfile: Codable, Hashable, Sendable {
    public var energy: Double
    public var brightness: Double
    public var pace: Double

    public init(energy: Double, brightness: Double, pace: Double) {
        self.energy = energy
        self.brightness = brightness
        self.pace = pace
    }

    public func similarity(to other: SoundProfile) -> Double {
        let d = pow(energy - other.energy, 2) + pow(brightness - other.brightness, 2) + pow(pace - other.pace, 2)
        return 1 - (d / 3).squareRoot()
    }
}

/// A song named by an import. It becomes playable when it is matched to a `Track`.
public struct SongReference: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval?
    /// The recording's worldwide code. It finds the exact same recording on another service.
    public var isrc: String?

    public init(title: String, artist: String, album: String = "", duration: TimeInterval? = nil, isrc: String? = nil) {
        self.isrc = isrc
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }
}

public struct PlaylistEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var trackID: UUID?
    public var reference: SongReference
    /// True for songs added by hand in this app, so a sync keeps them.
    public var addedHere: Bool?
    /// True once Apple Music was asked and doesn't have it. Songs not asked about yet are still waiting.
    public var notFound: Bool?

    public init(id: UUID = UUID(), trackID: UUID? = nil, reference: SongReference, addedHere: Bool? = nil) {
        self.addedHere = addedHere
        self.id = id
        self.trackID = trackID
        self.reference = reference
    }
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public enum Origin: String, Codable, Sendable {
        case local
        /// Synced from the user's Apple Music library.
        case appleMusic
        /// Imported from the data file Spotify gives a user on request.
        case spotifyFile
        /// Imported through Spotify login. Spotify's developer policy bans analyzing this data, so the
        /// recommender never sees it, and it is deleted when the user disconnects Spotify.
        case spotifyLogin
    }

    public var id: UUID
    public var name: String
    public var origin: Origin
    public var isLikedSongs: Bool
    public var appleID: String?
    public var entries: [PlaylistEntry]

    public init(id: UUID = UUID(), name: String, origin: Origin = .local, isLikedSongs: Bool = false,
                appleID: String? = nil, entries: [PlaylistEntry] = []) {
        self.appleID = appleID
        self.id = id
        self.name = name
        self.origin = origin
        self.isLikedSongs = isLikedSongs
        self.entries = entries
    }

    public var missing: [PlaylistEntry] { entries.filter { $0.trackID == nil } }

    /// Such as "100 songs, 3 waiting, 1 not found".
    public var summary: String {
        let absent = missing.count { $0.notFound == true }, waiting = missing.count - absent
        return ["\(entries.count.formatted()) songs", waiting > 0 ? "\(waiting.formatted()) waiting" : nil, absent > 0 ? "\(absent.formatted()) not found" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// Takes on an imported list's songs and order. Songs already found stay found, and songs only in this list stay on top.
    public mutating func merge(_ imported: [PlaylistEntry]) {
        let known = Dictionary(entries.map { ($0.reference, $0) }, uniquingKeysWith: { a, _ in a })
        let references = Set(imported.map(\.reference))
        entries = entries.filter { !references.contains($0.reference) } + imported.map { known[$0.reference] ?? $0 }
    }
}

/// One listen inside this app (or one row of the user's own Spotify history file).
public struct PlayEvent: Codable, Hashable, Sendable {
    public var trackID: UUID
    public var date: Date
    /// Share of the song that was heard, 0...1.
    public var heard: Double
    public var skipped: Bool

    public init(trackID: UUID, date: Date, heard: Double, skipped: Bool) {
        self.trackID = trackID
        self.date = date
        self.heard = min(max(heard, 0), 1)
        self.skipped = skipped
    }

    /// 1 is a full listen, 0 is an instant skip.
    public var reward: Double { skipped ? min(heard, 0.9) * 0.6 : max(heard, 0.6) }
}

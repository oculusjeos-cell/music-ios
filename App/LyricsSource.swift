import Foundation
import MusicCore

/// Finds the words of a song on lrclib.net, a free community database. Apple gives other apps no lyrics.
/// Only the song's title, artist, album and length are sent.
@MainActor
enum LyricsSource {
    enum Answer: Equatable { case found(Lyrics), none, offline }

    private static var known: [UUID: Answer] = [:]
    private static let folder = URL.cachesDirectory.appending(path: "Lyrics")

    static func lyrics(for track: Track) async -> Answer {
        if ProcessInfo.processInfo.arguments.contains("-uitest") { return .found(sample) }
        if let answer = known[track.id] { return answer }
        // Kept on the phone, so songs heard before have their words offline too.
        let file = folder.appending(path: "\(track.id.uuidString).json")
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Lyrics.self, from: data) {
            known[track.id] = .found(kept)
            return .found(kept)
        }
        do {
            guard let lyrics = try await fetch(track) else { known[track.id] = Answer.none; return .none }
            known[track.id] = .found(lyrics)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(lyrics).write(to: file, options: .atomic)
            return .found(lyrics)
        } catch { return .offline }
    }

    private static func fetch(_ track: Track) async throws -> Lyrics? {
        if track.duration > 0 {
            let exact = [("track_name", track.title), ("artist_name", track.artist), ("album_name", track.album), ("duration", "\(Int(track.duration.rounded()))")]
            if let data = try await ask("get", exact), let lyrics = (try? JSONDecoder().decode(LyricsRecord.self, from: data))?.lyrics { return lyrics }
        }
        // "Song (feat. Someone)" by "A & B" is often listed as plain "Song" by "A".
        let title = track.title.replacingOccurrences(of: #"\s*[\(\[](feat|ft|with)\b.*?[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        let artist = track.artist.components(separatedBy: " & ").first?.components(separatedBy: ", ").first ?? track.artist
        guard let data = try await ask("search", [("track_name", title), ("artist_name", artist)]) else { return nil }
        return LyricsRecord.best(try JSONDecoder().decode([LyricsRecord].self, from: data), artist: track.artist, duration: track.duration)
    }

    /// Returns nil if the site doesn't have it.
    private static func ask(_ path: String, _ fields: [(String, String)]) async throws -> Data? {
        var address = URLComponents(string: "https://lrclib.net/api/\(path)")!
        address.queryItems = fields.filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves "+" alone, which servers read as a space.
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: address.url!, timeoutInterval: 15)
        request.setValue("LyricsClient/1.0", forHTTPHeaderField: "User-Agent")
        for attempt in 0..<3 {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200?: return data
            case 404?: return nil
            default: if attempt < 2 { try await Task.sleep(for: .seconds(1)) } // The site is busy.
            }
        }
        throw URLError(.badServerResponse)
    }

    private static let sample = Lyrics(lines: ["Headlights on an empty road", "Every sign is one I know", "Radio is humming low", "And I am almost home",
                                               "", "Count the bridges, count the lights", "Leave the city out of sight", "Nothing left to do tonight", "But drive on, drive on"]
        .enumerated().map { .init(time: Double($0.offset) * 24, text: $0.element) })
}

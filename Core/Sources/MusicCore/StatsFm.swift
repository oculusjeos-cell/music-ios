import Foundation

/// Reads answers from stats.fm, where the user already keeps their Spotify statistics.
/// Its answers aren't documented by stats.fm itself, so anything missing is tolerated.
public enum StatsFm {
    /// Accepts "name", "@name" or a link to the profile.
    public static func username(in text: String) -> String? {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: #"^(https?://)?(www\.)?stats\.fm/"#, with: "", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: #"^(user|u)/"#, with: "", options: .regularExpression)
        name = String(name.prefix { !"/?#".contains($0) })
        if name.first == "@" { name.removeFirst() }
        return name.isEmpty || name.contains(where: \.isWhitespace) ? nil : name
    }

    public static func range(_ range: ListeningProfile.Range) -> String {
        switch range { case .month: "weeks"; case .halfYear: "months"; case .lifetime: "lifetime" }
    }

    public struct Row<Item: Sendable>: Sendable {
        public let position: Int
        public let hasCount: Bool
        public let item: Item
    }

    public static func songs(_ data: Data, _ range: ListeningProfile.Range) throws -> [Row<ListeningProfile.Song>] {
        try JSONDecoder().decode(List<TopTrack>.self, from: data).items.compactMap { row in
            guard let track = row.track, let artist = track.artists?.first?.name else { return nil }
            let duration = track.durationMs.map { $0 / 1000 }
            let position = row.position ?? 1
            let plays = row.streams ?? guess(position, range)
            return Row(position: position, hasCount: row.streams != nil, item: .init(
                title: track.name, artist: artist, album: track.albums?.first?.name ?? "", plays: plays,
                seconds: row.playedMs.map { $0 / 1000 } ?? 0, duration: duration, appleID: track.externalIds?.appleMusic?.first))
        }
    }

    public static func artists(_ data: Data, _ range: ListeningProfile.Range) throws -> [Row<ListeningProfile.Artist>] {
        try JSONDecoder().decode(List<TopArtist>.self, from: data).items.compactMap { row in
            guard let name = row.artist?.name else { return nil }
            let position = row.position ?? 1
            return Row(position: position, hasCount: row.streams != nil,
                       item: .init(name: name, plays: row.streams ?? guess(position, range) * 2, seconds: row.playedMs.map { $0 / 1000 } ?? 0))
        }
    }

    public static func totals(_ data: Data) throws -> (plays: Int, seconds: TimeInterval) {
        let answer = try JSONDecoder().decode(Totals.self, from: data)
        let values = answer.items ?? answer.item
        return (Int(values?.count ?? 0), (values?.durationMs ?? 0) / 1000)
    }

    /// Without a paid plan stats.fm gives the order but no counts. Plays usually fall off like this down the list.
    private static func guess(_ position: Int, _ range: ListeningProfile.Range) -> Double {
        let top: Double = switch range { case .month: 30; case .halfYear: 90; case .lifetime: 250 }
        return max(1, top / pow(Double(max(position, 1)), 0.6))
    }

    private struct List<Row: Decodable>: Decodable { let items: [Row] }
    private struct Named: Decodable { let name: String }
    private struct TopTrack: Decodable { let position: Int?; let streams: Double?; let playedMs: Double?; let track: Track? }
    private struct TopArtist: Decodable { let position: Int?; let streams: Double?; let playedMs: Double?; let artist: Named? }
    private struct Track: Decodable {
        let name: String
        let durationMs: Double?
        let artists: [Named]?
        let albums: [Named]?
        let externalIds: ExternalIDs?
    }

    private struct ExternalIDs: Decodable {
        let appleMusic: [String]?
        private enum Keys: String, CodingKey { case appleMusic }
        init(from decoder: Decoder) throws { appleMusic = try? decoder.container(keyedBy: Keys.self).decode([String].self, forKey: .appleMusic) }
    }

    private struct Totals: Decodable {
        struct Values: Decodable { let count: Double?; let durationMs: Double? }
        let items: Values?
        let item: Values?
    }
}

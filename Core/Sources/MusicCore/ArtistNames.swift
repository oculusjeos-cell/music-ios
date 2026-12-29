import Foundation

/// Reads who made a song from the names a service gives it.
public enum ArtistNames {
    /// "A, B feat. C" becomes A, B and C. "A & B" stays whole, because many bands are called that.
    public static func split(_ artist: String, title: String = "") -> [String] {
        var parts = [artist]
        // The comma in "Tyler, The Creator" is part of the name.
        for mark in [#"(?i)\s*[\(\[]?\b(?:feat\.?|ft\.?|featuring)\s+"#, #",\s+(?!The\b)"#] { parts = parts.flatMap { cut($0, at: mark) } }
        let guests = title.range(of: #"(?i)[\(\[](?:feat\.?|ft\.?|featuring)\s+[^\)\]]+"#, options: .regularExpression).map { range in
            cut(title[range].replacingOccurrences(of: #"(?i)^.(?:feat\.?|ft\.?|featuring)\s+"#, with: "", options: .regularExpression), at: #",\s+(?!The\b)|\s+&\s+"#)
        } ?? []
        var seen = Set<String>()
        return (parts + guests).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " )]")) }.filter { !$0.isEmpty && seen.insert(plain($0)).inserted }
    }

    private static func cut(_ text: String, at pattern: String) -> [String] {
        text.replacingOccurrences(of: pattern, with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
    }

    public static func plain(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// Finds an artist among the names on a song, as the main one or a guest, without mistaking "Samson" for "The Real Samson".
    public struct Finder {
        private let name: String
        private let pattern: NSRegularExpression?

        public init(_ artist: String) {
            name = ArtistNames.plain(artist)
            let mark = #"(?:,|&|\+|/|\b(?:x|and|with|feat|ft|featuring|vs)\b\.?)"#
            pattern = try? NSRegularExpression(pattern: "(?:^|\(mark)\\s*)\(NSRegularExpression.escapedPattern(for: name))(?:$|\\s*[\\)\\]]|\\s*\(mark))")
        }

        public func isOn(_ track: Track) -> Bool {
            guard !name.isEmpty else { return false }
            let artist = ArtistNames.plain(track.artist)
            if artist == name { return true }
            if artist.contains(name), matches(artist) { return true }
            // Guests are often named only in the title.
            guard let guests = track.title.range(of: #"(?i)\b(?:feat\.?|ft\.?|featuring)\s.*$"#, options: .regularExpression) else { return false }
            let named = ArtistNames.plain(String(track.title[guests]))
            return named.contains(name) && matches(named)
        }

        private func matches(_ text: String) -> Bool {
            pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}

/// A song the user kept, with the names of the playlists it is in.
public struct SavedSong: Hashable, Identifiable, Sendable {
    public var track: Track
    public var lists: [String]
    public var id: UUID { track.id }

    /// The songs of one artist that are in the library or in a playlist, each once, by title.
    public static func by(_ artist: String, tracks: [Track], playlists: [Playlist]) -> [SavedSong] {
        let finder = ArtistNames.Finder(artist)
        var lists: [UUID: [String]] = [:]
        for list in playlists {
            for id in Set(list.entries.compactMap(\.trackID)) { lists[id, default: []].append(list.name) }
        }
        var found: [SavedSong] = [], places: [String: Int] = [:]
        for track in tracks where (track.inLibrary || lists[track.id] != nil) && finder.isOn(track) {
            let own = lists[track.id] ?? [], key = Recommender.songKey(track)
            // The same song can be here twice, for example from the single and from the album.
            if let place = places[key] {
                if found[place].lists.isEmpty, !own.isEmpty { found[place].track = track }
                found[place].lists += own.filter { !found[place].lists.contains($0) }
            } else {
                places[key] = found.count
                found.append(SavedSong(track: track, lists: own))
            }
        }
        return found.sorted { $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending }
    }
}

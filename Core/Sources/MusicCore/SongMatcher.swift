import Foundation

/// Finds the user's own file for a song named by an import.
public struct SongMatcher {
    private var byTitle: [String: [Track]] = [:]

    public init(tracks: [Track]) {
        for track in tracks { byTitle[Self.coreTitle(track.title), default: []].append(track) }
    }

    public func match(_ reference: SongReference) -> Track? {
        let candidates = byTitle[Self.coreTitle(reference.title)] ?? []
        return candidates
            .compactMap { track -> (Track, Double)? in
                guard let score = Self.score(reference, track) else { return nil }
                return (track, score)
            }
            .max { a, b in
                // Between equally good matches, the better audio wins.
                abs(a.1 - b.1) > 0.15 ? a.1 < b.1 : (a.0.quality ?? .lossy) < (b.0.quality ?? .lossy)
            }?.0
    }

    static func score(_ reference: SongReference, _ track: Track) -> Double? {
        guard Self.artistsOverlap(reference.artist, track.artist) else { return nil }
        // A live take or a remix is a different recording, never a stand-in for the studio one.
        guard Self.versionTags(reference.title) == Self.versionTags(track.title) else { return nil }
        var score = 1.0
        if let wanted = reference.duration, wanted > 0, track.duration > 0 {
            let gap = abs(wanted - track.duration)
            guard gap < 20 else { return nil }
            score += 1 - gap / 20
        }
        if !reference.album.isEmpty, albumName(reference.album) == albumName(track.album) { score += 0.5 }
        return score
    }

    /// Apple adds "- Single" and "- EP" to album names, which Spotify doesn't.
    static func albumName(_ album: String) -> String {
        normalize(album.replacingOccurrences(of: #"(?i)\s+-\s+(single|ep)\s*$"#, with: "", options: .regularExpression))
    }

    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
        let words = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(words).split(separator: " ").joined(separator: " ")
    }

    /// The title without "(feat. X)", "- Remastered 2011", "[Live]" and the like.
    static func coreTitle(_ title: String) -> String {
        var text = title
        for pattern in [#"[\(\[][^\)\]]*[\)\]]"#, #"\s[-\u2013\u2014]\s.*$"#, #"(?i)\s(feat|ft)\.?\s.*$"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let core = normalize(text)
        return core.isEmpty ? normalize(title) : core
    }

    static func versionTags(_ title: String) -> Set<String> {
        let core = Set(coreTitle(title).split(separator: " "))
        let extra = Set(normalize(title).split(separator: " ")).subtracting(core)
        let tags: Set<Substring> = ["live", "remix", "acoustic", "instrumental", "karaoke", "demo", "sped", "slowed"]
        return Set(extra.intersection(tags).map(String.init))
    }

    static func artistsOverlap(_ a: String, _ b: String) -> Bool {
        let left = normalize(a), right = normalize(b)
        if left == right { return true }
        return !artistNames(a).isDisjoint(with: artistNames(b))
    }

    static func artistNames(_ text: String) -> Set<String> {
        let split = text.replacingOccurrences(of: #"(?i)\s*(,|;|/|&|\bfeat\.?|\bft\.?|\bwith\b|\bx\b)\s*"#, with: "\n",
                                              options: .regularExpression)
        return Set(split.split(separator: "\n").map { normalize(String($0)) }.filter { !$0.isEmpty })
    }
}

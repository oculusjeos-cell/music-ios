import Foundation

/// Chooses the new songs that smart shuffle mixes in.
public enum Suggestions {
    /// `ranked` is best first. Takes turns between artists the user has and artists that are new, with one song per artist,
    /// so a few loved artists can't fill the whole list.
    public static func choose(from ranked: [Track], knownArtists: Set<String>, count: Int) -> [Track] {
        var used: Set<String> = [], familiar: [Track] = [], new: [Track] = []
        for track in ranked {
            let artist = Recommender.mainArtist(track.artist)
            guard used.insert(artist).inserted else { continue }
            if knownArtists.contains(artist) { familiar.append(track) } else { new.append(track) }
        }
        var result: [Track] = []
        var takesNew = true
        while result.count < count, !(familiar.isEmpty && new.isEmpty) {
            if takesNew ? !new.isEmpty : familiar.isEmpty { result.append(new.removeFirst()) } else { result.append(familiar.removeFirst()) }
            takesNew.toggle()
        }
        return result
    }

    /// Songs that are really new: not in the library under any version, and never played or skipped before.
    public static func fresh(_ found: [Track], library: [Track], heard: [Track]) -> [Track] {
        let known = SongMatcher(tracks: library + heard)
        let ids = Set((library + heard).compactMap(\.appleID))
        var seen: Set<String> = []
        return found.filter { track in
            guard let id = track.appleID, !ids.contains(id), seen.insert(Recommender.songKey(track)).inserted else { return false }
            return known.match(SongReference(title: track.title, artist: track.artist)) == nil
        }
    }
}

/// Works out the smallest change that turns the songs a player already holds into the wanted ones.
public enum QueueDiff {
    /// How many of the songs after the current one can stay. Everything after them is to be replaced.
    /// Returns nil when nothing needs to change: the songs agree and at least `enough` of them are lined up.
    public static func keep<ID: Equatable>(existing: [ID], wanted: [ID], enough: Int = 20) -> Int? {
        let same = zip(existing, wanted).prefix { $0 == $1 }.count
        if same == existing.count, same == wanted.count || same >= enough { return nil }
        return same
    }

    public enum Addition: Equatable, Sendable { case none, add(Int, atEnd: Bool), rebuild }

    /// How to reach the wanted list by only adding songs, right after the current one or at the end.
    /// Songs still lined up past the end of `wanted` do no harm.
    public static func addition<ID: Equatable>(existing: [ID], wanted: [ID], enough: Int = 20) -> Addition {
        func agree(_ a: ArraySlice<ID>, _ b: ArraySlice<ID>) -> Bool { zip(a, b).allSatisfy { $0 == $1 } }
        if agree(existing[...], wanted[...]), !(wanted.isEmpty && !existing.isEmpty) {
            if existing.count >= min(wanted.count, enough) { return existing.count > wanted.count && wanted.count < enough ? .rebuild : .none }
            return .add(wanted.count - existing.count, atEnd: true)
        }
        for count in 1...10 where count < wanted.count && !existing.isEmpty {
            // Only a window of the wanted list is known, so a song or so may have dropped off its end.
            let isWhole = existing.count == wanted.count - count || (wanted.count >= enough && existing.count <= wanted.count)
            // A song moved up is still further down too, so it can't just be added.
            if isWhole, agree(wanted.dropFirst(count), existing[...]), !wanted.prefix(count).contains(where: existing.contains) { return .add(count, atEnd: false) }
        }
        return .rebuild
    }
}

/// Works out the smallest change that turns the songs a player already holds into the wanted ones.
public enum QueueDiff {
    /// How many of the songs after the current one can stay. Everything after them is to be replaced.
    /// Returns nil when nothing needs to change: the songs agree and at least `enough` of them are lined up.
    public static func keep<ID: Equatable>(existing: [ID], wanted: [ID], enough: Int = 20) -> Int? {
        let same = zip(existing, wanted).prefix { $0 == $1 }.count
        if same == existing.count, same == wanted.count || same >= enough { return nil }
        return same
    }
}

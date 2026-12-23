import Foundation

/// The words of a song, with times if they are known.
public struct Lyrics: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public var time: TimeInterval?
        public var text: String
        public init(time: TimeInterval?, text: String) { self.time = time; self.text = text }
    }

    public var lines: [Line]
    public var isInstrumental: Bool
    public var isTimed: Bool { lines.first?.time != nil }

    public init(lines: [Line], isInstrumental: Bool = false) {
        self.lines = lines
        self.isInstrumental = isInstrumental
    }

    public init(plain: String) {
        lines = plain.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
            .map { Line(time: nil, text: $0.trimmingCharacters(in: .whitespaces)) }
        isInstrumental = false
    }

    /// Reads the LRC format: "[01:23.45] words". A line sung more than once can carry several times.
    /// Returns nil if no line has a time.
    public init?(lrc: String) {
        var found: [Line] = [], offset: TimeInterval = 0
        for row in lrc.components(separatedBy: .newlines) {
            var rest = Substring(row.trimmingCharacters(in: .whitespaces)), times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                let parts = tag.split(separator: ":", maxSplits: 1)
                if parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) {
                    times.append(minutes * 60 + seconds)
                } else if parts.count == 2, parts[0].lowercased() == "offset", let shift = Double(parts[1].trimmingCharacters(in: .whitespaces)) {
                    offset = shift / 1000 // A positive offset shows the words sooner.
                } else if times.isEmpty, parts.count != 2 { break }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            found += times.map { Line(time: $0, text: text) }
        }
        guard !found.isEmpty else { return nil }
        lines = found.map { Line(time: max(0, $0.time! - offset), text: $0.text) }.sorted { $0.time! < $1.time! }
        isInstrumental = false
    }

    /// The line being sung at `position`, or nil before the first one.
    public func index(at position: TimeInterval) -> Int? {
        guard isTimed else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time! <= position { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }
}

/// One answer from lrclib.net, a free community database of lyrics.
public struct LyricsRecord: Decodable, Sendable {
    public var artistName: String?
    public var duration: Double?
    public var instrumental: Bool?
    public var plainLyrics: String?
    public var syncedLyrics: String?

    public var lyrics: Lyrics? {
        if instrumental == true { return Lyrics(lines: [], isInstrumental: true) }
        if let timed = syncedLyrics.flatMap(Lyrics.init(lrc:)) { return timed }
        return plainLyrics.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Lyrics(plain: $0) }
    }

    /// The best of several answers for a song: the right length first, then timed over plain. Other lengths are other recordings,
    /// whose times would be wrong.
    public static func best(_ records: [LyricsRecord], artist: String, duration: TimeInterval) -> Lyrics? {
        let wanted = artist.lowercased()
        let fitting = records.filter { record in
            guard let name = record.artistName?.lowercased(), !name.isEmpty, wanted.contains(name) || name.contains(wanted) else { return false }
            return duration == 0 || abs((record.duration ?? 0) - duration) <= 3
        }
        return (fitting.first { $0.syncedLyrics?.isEmpty == false } ?? fitting.first { $0.lyrics != nil })?.lyrics
    }
}

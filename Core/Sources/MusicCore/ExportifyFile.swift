import Foundation

/// Reads the zip that exportify.app makes: one CSV per playlist, plus liked songs and saved albums.
public enum ExportifyFile {
    public enum Failure: Error { case unreadable }

    /// `inflate` unpacks raw deflate data. Exportify stores files unpacked, so it is only needed if that changes.
    public static func read(_ data: Data, inflate: (Data) throws -> Data = { _ in throw Failure.unreadable }) throws -> [ImportedPlaylist] {
        let files = try Zip.files(in: data, inflate: inflate).filter { $0.name.lowercased().hasSuffix(".csv") && $0.name != "saved_albums.csv" }
        guard !files.isEmpty else { throw Failure.unreadable }
        return files.map { file in
            // Liked songs are always "liked.csv". A playlist with that name gets a number added.
            let base = String(file.name.dropLast(4))
            return ImportedPlaylist(name: base == "liked" ? "Liked Songs" : title(base), isLikedSongs: base == "liked", songs: songs(in: String(decoding: file.data, as: UTF8.self)))
        }
    }

    /// Columns are read by position, because Exportify translates their names.
    static func songs(in text: String) -> [SongReference] {
        CSV.rows(text).dropFirst().compactMap { row in
            guard row.count >= 17, !row[1].isEmpty else { return nil }
            return SongReference(title: row[1], artist: row[3].replacingOccurrences(of: "\\,", with: ","), album: row[5], duration: Double(row[12]).map { $0 / 1000 },
                                 isrc: row[16].count == 12 ? row[16].uppercased() : nil)
        }
    }

    /// File names are lowercase with underscores, so "late_night_drives" becomes "Late Night Drives".
    static func title(_ name: String) -> String {
        let words = name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.isEmpty ? "Playlist" : words.joined(separator: " ")
    }
}

enum CSV {
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = String.UnicodeScalarView(), quoted = false
        var scalars = text.unicodeScalars.makeIterator()
        var next = scalars.next()
        if next == "\u{FEFF}" { next = scalars.next() }
        func finishField() { row.append(String(field)); field.removeAll() }
        func finishRow() { finishField(); if row != [""] { rows.append(row) }; row = [] }
        while let c = next {
            next = scalars.next()
            if quoted {
                if c != "\"" { field.append(c) } else if next == "\"" { field.append(c); next = scalars.next() } else { quoted = false }
            } else if c == "\"" { quoted = true } else if c == "," { finishField() } else if c == "\n" { finishRow() } else if c != "\r" { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { finishRow() }
        return rows
    }
}

enum Zip {
    static func files(in data: Data, inflate: (Data) throws -> Data, where isWanted: (String) -> Bool = { _ in true }) throws -> [(name: String, data: Data)] {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ size: Int) throws -> Int {
            guard at >= 0, at + size <= bytes.count else { throw ExportifyFile.Failure.unreadable }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1)
            .first(where: { (try? number($0, 4)) == 0x0605_4B50 }) else { throw ExportifyFile.Failure.unreadable }
        var at = try number(end + 16, 4), result: [(String, Data)] = []
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x0201_4B50 else { throw ExportifyFile.Failure.unreadable }
            let method = try number(at + 10, 2), size = try number(at + 20, 4), nameSize = try number(at + 28, 2)
            let start = try number(at + 42, 4)
            guard at + 46 + nameSize <= bytes.count else { throw ExportifyFile.Failure.unreadable }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameSize)], as: UTF8.self)
            let body = start + 30 + (try number(start + 26, 2)) + (try number(start + 28, 2))
            guard body + size <= bytes.count else { throw ExportifyFile.Failure.unreadable }
            let packed = Data(bytes[body..<(body + size)])
            if isWanted(name) { result.append((name, method == 0 ? packed : try inflate(packed))) }
            at += 46 + nameSize + (try number(at + 30, 2)) + (try number(at + 32, 2))
        }
        return result
    }
}

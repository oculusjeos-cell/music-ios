import MusicCore
import UIKit

/// Shares the library with Redline's Drive mode, carries on from what Redline was playing, and learns from it.
@MainActor
final class DriveShare {
    private let library: Library
    private let player: Player
    private let store: MusicShareStore?
    /// Keychain work, in order and off the main thread.
    private let disk = DispatchQueue(label: "beatsnav.share", qos: .utility)

    init(library: Library, player: Player) {
        self.library = library
        self.player = player
        store = ProcessInfo.processInfo.arguments.contains("-uitest") ? nil : MusicShareStore()
        player.onChange = { [weak self] in self?.shareSession() }
    }

    /// Puts out the mix, liked songs and playlists for Redline. Songs that are only files stay here.
    func shareLibrary() {
        guard let store, library.loadError == nil, !library.tracks.isEmpty else { return }
        var shelf = MusicShare.Shelf()
        let picks = library.recommender.picks(.init(count: 80, adventure: player.adventure))
        shelf.add(id: "mix", name: "Your mix", kind: .mix, songs: picks.compactMap { library.byID[$0.trackID].flatMap(song) })
        for list in library.playlists.filter(\.isLikedSongs) + library.playlists.filter({ !$0.isLikedSongs }).prefix(60) {
            let songs = library.tracks(in: list).compactMap(song)
            shelf.add(id: list.id.uuidString, name: list.name, kind: list.isLikedSongs ? .liked : .playlist,
                      songs: Array(songs.prefix(list.isLikedSongs ? 3000 : 500)))
        }
        shelf.liked = Set(shelf.songs.map(\.id).filter(library.isLiked))
        let ready = shelf
        disk.async { store.write(ready) }
    }

    /// Says what is playing, so Redline can carry on from the same second.
    func shareSession() {
        guard let store, let session = self.session() else { return }
        disk.async { store.write(session) }
    }

    /// Learns from what was played, skipped and liked in Redline, and takes over its song when it is the newer one.
    func collect() {
        guard let store else { return }
        disk.async { [weak self] in
            let notes = store.readNotes(), session = store.readSession()
            Task { @MainActor in self?.take(notes, session, store) }
        }
    }

    /// Opens Redline's Drive mode, where the song goes on.
    func openDriveMode() {
        let next = self.session()
        disk.async { [store] in
            if let next { store?.write(next) }
            Task { @MainActor [weak self] in
                let playing = self?.player.isPlaying == true
                guard let url = URL(string: "redline://drive" + (playing ? "?play=1" : "")) else { return }
                if await !UIApplication.shared.open(url) { self?.player.errorMessage = "Install Redline to use Drive mode." }
            }
        }
    }

    private func take(_ notes: [MusicShare.Note], _ session: MusicShare.Session?, _ store: MusicShareStore) {
        for note in notes {
            if let track = library.byID[note.song] {
                if let heard = note.heard { library.log(PlayEvent(trackID: track.id, date: note.date, heard: heard, skipped: note.skipped ?? false)) }
                if let liked = note.liked, liked != library.isLiked(track.id) { library.toggleLike(track) }
            }
        }
        // Saved first, so a crash between the two can't lose them.
        if !notes.isEmpty { library.saveNow() }
        disk.async { for note in notes { store.remove(note) } }
        guard let session, session.side == .redline, let place = session.place(at: Date()) else { return }
        player.adopt(session.songs[place.index...].compactMap { library.byID[$0.id] }, at: place.position)
    }

    private func session() -> MusicShare.Session? {
        guard let current = player.current, let first = song(current) else { return nil }
        let next = player.queue.upNext.prefix(100).compactMap { library.byID[$0].flatMap(song) }
        return MusicShare.Session(side: .beatsnav, isPlaying: player.isPlaying, position: player.livePosition, songs: [first] + next)
    }

    private func song(_ track: Track) -> MusicShare.Song? {
        guard let appleID = track.appleID else { return nil }
        let art = track.artworkURL.flatMap { $0.isFileURL ? nil : $0 }
        return MusicShare.Song(id: track.id, title: track.title, artist: track.artist, duration: track.duration, appleID: appleID, artwork: art)
    }
}

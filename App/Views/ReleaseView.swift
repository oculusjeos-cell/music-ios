import MusicCore
import SwiftUI

/// The songs of any album or single on Apple Music.
struct ReleaseView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var release: NewReleases.Release
    @State private var songs: [Track] = []
    @State private var problem: String?

    init(release: NewReleases.Release) { _release = State(initialValue: release) }

    private var subtitle: String {
        guard release.date > .distantPast else { return release.artist }
        // The day matters for something new, the year for everything else.
        let isNew = Date().timeIntervalSince(release.date) < 300 * 86_400
        return "\(release.artist), \(release.date.formatted(isNew ? .dateTime.month(.wide).day() : .dateTime.year()))"
    }

    var body: some View {
        let tracks = songs.map(library.stored)
        let isSaved = !tracks.isEmpty && tracks.allSatisfy(library.has)
        List {
            CollectionHeader(title: release.title, subtitle: subtitle, tracks: tracks, artist: ArtistRef(name: release.artist, songID: release.songID ?? songs.first?.appleID)) {
                ArtView(track: release.cover, size: 200, radius: 16)
            }
            if tracks.isEmpty {
                Group { if let problem { Text(problem).foregroundStyle(.secondary) } else { ProgressView() } }
                    .frame(maxWidth: .infinity).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, showsAdd: true) { player.play(tracks, startingAt: index) }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { ArtBackdrop(track: release.cover, reach: .center) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(isSaved ? "In your library" : "Add to library", systemImage: isSaved ? "checkmark" : "plus") {
                for track in tracks where !library.has(track) { library.save(track) }
            }
            .disabled(tracks.isEmpty || isSaved)
        }
        .task {
            guard songs.isEmpty else { return }
            // Looking at an album never changes the library.
            do { (release, songs) = try await NewReleases.open(release) } catch { problem = AppleMusic.explain(error); DiagnosticLog.failed("album", error) }
        }
    }
}

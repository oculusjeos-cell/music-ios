import MusicCore
import SwiftUI

/// The songs of a new album or single, before it is in the library.
struct ReleaseView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let release: NewReleases.Release
    @State private var ids: [UUID] = []
    @State private var problem: String?

    var body: some View {
        let tracks = ids.compactMap { library.byID[$0] }
        let isSaved = !tracks.isEmpty && tracks.allSatisfy(\.inLibrary)
        List {
            CollectionHeader(title: release.title, subtitle: "\(release.artist), \(release.date.formatted(.dateTime.month(.wide).day()))", tracks: tracks) {
                ArtView(track: release.cover, size: 200, radius: 16)
            }
            if tracks.isEmpty {
                Group { if let problem { Text(problem).foregroundStyle(.secondary) } else { ProgressView() } }
                    .frame(maxWidth: .infinity).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track) { player.play(tracks, startingAt: index) }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { ArtBackdrop(track: release.cover, reach: .center) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(isSaved ? "In your library" : "Add to library", systemImage: isSaved ? "checkmark" : "plus") {
                for track in tracks { library.update(track.id) { $0.inLibrary = true; $0.addedAt = Date() } }
            }
            .disabled(tracks.isEmpty || isSaved)
        }
        .task {
            guard ids.isEmpty else { return }
            // Kept outside the library until the user adds them.
            do { ids = try await NewReleases.songs(of: release).map { library.add($0).id } } catch { problem = AppleMusic.explain(error) }
        }
    }
}

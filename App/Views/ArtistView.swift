import MusicCore
import SwiftUI

/// Everything by one artist: the user's own songs first, then all their music on Apple Music.
struct ArtistView: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator
    @Environment(Player.self) private var player
    let artist: ArtistRef
    @State private var page: ArtistPage?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        let name = page?.artist.name ?? artist.name
        let saved = library.saved(by: name), top = (page?.topSongs ?? []).map(library.stored)
        let cover = page?.artist.artworkURL != nil ? page?.artist.cover : saved.first?.track ?? page?.artist.cover ?? artist.cover
        // Their best known songs come first, then the rest of what the user has.
        let playable = top + saved.map(\.track).filter { song in !top.contains { $0.id == song.id } }
        List {
            CollectionHeader(title: name, subtitle: page?.genre ?? "Artist", tracks: playable) { ArtView(track: cover, size: 200, radius: 100) }
            if !saved.isEmpty {
                section("Your songs", count: saved.count, all: saved.count > 4 ? .savedSongs(ArtistRef(name: name)) : nil) {
                    SavedRows(songs: saved, shown: 4)
                }
            }
            if !top.isEmpty {
                section("Top songs", all: top.count > 5 ? .songs(title: "Top songs", top) : nil) {
                    ForEach(Array(top.prefix(5).enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track, note: track.album, showsAdd: true) { player.play(top, startingAt: index) }.listRowBackground(Color.clear)
                    }
                }
            }
            ForEach(page?.shelves ?? []) { shelf in
                section(shelf.title, all: shelf.releases.count > 3 ? .releases(shelf) : nil) {
                    row(shelf.releases.prefix(20)) { release in
                        Button { navigator.open(.release(release)) } label: { ReleaseCard(release: release).frame(width: 140) }
                    }
                }
            }
            if let similar = page?.similar, !similar.isEmpty {
                section("Similar artists") {
                    row(similar.prefix(15)) { other in
                        Button { navigator.open(.artist(other)) } label: {
                            CoverCard(track: other.cover, title: other.name, subtitle: "", isRound: true).frame(width: 110)
                        }
                    }
                }
            }
            if page == nil {
                Group {
                    if let problem {
                        VStack(spacing: 10) {
                            Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Try again") { self.problem = nil; attempt += 1 }.buttonStyle(.bordered)
                        }
                    } else { ProgressView() }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 20).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { ArtBackdrop(track: cover, reach: .center) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Start a mix from this", systemImage: "sparkles") { player.startMix(seeds: Array(playable.shuffled().prefix(20))) }
                .disabled(playable.isEmpty)
        }
        .task(id: attempt) {
            guard page == nil else { return }
            do { page = try await ArtistPage.load(artist) } catch {
                guard !Task.isCancelled else { return }
                problem = AppleMusic.explain(error)
                DiagnosticLog.failed("artist page", error)
            }
        }
    }

    private func section<Content: View>(_ title: String, count: Int? = nil, all: Navigator.Route? = nil, @ViewBuilder content: () -> Content) -> some View {
        Group {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold())
                if let count { Text(count.formatted()).font(.subheadline).foregroundStyle(.secondary) }
                Spacer()
                if let all {
                    Button("See all") { navigator.open(all) }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
                        .accessibilityLabel("See all \(title.lowercased())")
                }
            }
            .padding(.top, 14).listRowSeparator(.hidden).listRowBackground(Color.clear)
            content()
        }
    }

    private func row<Items: RandomAccessCollection, Card: View>(_ items: Items, @ViewBuilder card: @escaping (Items.Element) -> Card) -> some View where Items.Element: Identifiable {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) { ForEach(items) { card($0) } }.buttonStyle(.plain)
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
        .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// Songs the user has, each with the playlists it is in.
private struct SavedRows: View {
    @Environment(Player.self) private var player
    let songs: [SavedSong]
    var shown = Int.max

    var body: some View {
        let tracks = songs.map(\.track)
        ForEach(Array(songs.prefix(shown).enumerated()), id: \.element.id) { index, song in
            TrackRow(track: song.track, note: song.lists.isEmpty ? "In your library" : "In " + song.lists.joined(separator: ", ")) {
                player.play(tracks, startingAt: index)
            }
            .listRowBackground(Color.clear)
        }
    }
}

/// All of the user's songs by one artist.
struct SavedSongsView: View {
    @Environment(Library.self) private var library
    let artist: ArtistRef

    var body: some View {
        let songs = library.saved(by: artist.name)
        List {
            PlayButtons(tracks: songs.map(\.track)).listRowSeparator(.hidden).listRowBackground(Color.clear)
            SavedRows(songs: songs)
        }
        .listStyle(.plain)
        .navigationTitle("Your songs by \(artist.name)").navigationBarTitleDisplayMode(.inline)
    }
}

struct SongListView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let title: String
    let songs: [Track]

    var body: some View {
        let tracks = songs.map(library.stored)
        List {
            PlayButtons(tracks: tracks).listRowSeparator(.hidden).listRowBackground(Color.clear)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, note: track.album, showsAdd: true) { player.play(tracks, startingAt: index) }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

struct ReleaseGrid: View {
    let shelf: ArtistPage.Shelf

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 18) {
                ForEach(shelf.releases) { release in
                    NavigationLink(value: Navigator.Route.release(release)) { ReleaseCard(release: release) }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle(shelf.title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReleaseCard: View {
    let release: NewReleases.Release
    var body: some View { CoverCard(track: release.cover, title: release.title, subtitle: release.date.formatted(.dateTime.year())) }
}

/// The small popup behind a song's name: its album, and everyone on it.
struct SongLinks: View {
    @Environment(Navigator.self) private var navigator
    let track: Track
    /// Apple's own list of artists, once it is known.
    var artists: [ArtistRef] = []

    var body: some View {
        if track.appleID != nil {
            Button { navigator.openAlbum(of: track) } label: {
                Text("Go to album")
                if !track.album.isEmpty { Text(track.album) }
                Image(systemName: "square.stack")
            }
        }
        ForEach(artists.isEmpty ? track.namedArtists : artists) { artist in
            Button { navigator.open(.artist(artist)) } label: {
                Text("Go to artist")
                Text(artist.name)
                Image(systemName: "music.mic")
            }
        }
    }
}

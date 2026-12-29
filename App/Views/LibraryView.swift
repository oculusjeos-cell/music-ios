import MusicCore
import SwiftUI

/// Everything on one page. The chips switch what is shown without leaving it.
struct LibraryView: View {
    enum Shelf: String, CaseIterable { case playlists = "Playlists", artists = "Artists", albums = "Albums", songs = "Songs" }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @AppStorage("shelf") private var shelf = Shelf.playlists
    @State private var offlineOnly = false
    @State private var filter = ""
    @State private var showsImport = false
    @State private var asksName = false
    @State private var newName = ""
    @State private var deleting: Playlist?
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                chips
                ImportStatus()
                switch shelf {
                case .playlists: playlists
                case .artists: groups(library.artists, round: true)
                case .albums: groups(library.albums, round: false)
                case .songs: songs
                }
            }
            .padding()
        }
        .navigationTitle("Library")
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Find in \(shelf.rawValue.lowercased())")
        .toolbar {
            Menu("Add", systemImage: "plus") {
                Button("Import music", systemImage: "square.and.arrow.down") { showsImport = true }
                Button("New playlist", systemImage: "music.note.list") { newName = ""; asksName = true }
            }
        }
        .sheet(isPresented: $showsImport) { NavigationStack { ImportView() } }
        .alert("New playlist", isPresented: $asksName) {
            TextField("Name", text: $newName)
            Button("Create") { if !newName.isEmpty { library.addPlaylist(Playlist(name: newName)) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this playlist")? Its songs stay in your library.",
                            isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible) {
            Button("Delete playlist", role: .destructive) { if let deleting { library.removePlaylist(deleting.id) } }
        }
        .task { await AppleMusic.refreshDownloads(in: library) }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Shelf.allCases, id: \.self) { item in chip(item.rawValue, isOn: shelf == item) { shelf = item } }
                chip(nil, icon: "arrow.down.circle.fill", isOn: offlineOnly) { offlineOnly.toggle() }
            }
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: shelf)
    }

    private func chip(_ title: String?, icon: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                if let title { Text(title) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? .black : .white)
            .padding(.horizontal, 15).frame(height: 38)
            .background(isOn ? Color.white : Color.white.opacity(0.12), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? "Offline only")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func matches(_ text: String) -> Bool { filter.isEmpty || text.localizedCaseInsensitiveContains(filter) }

    @ViewBuilder private var playlists: some View {
        let lists = library.playlists.filter { matches($0.name) && (!offlineOnly || library.tracks(in: $0).contains(where: \.isOffline)) }
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(lists) { list in
                NavigationLink(value: Navigator.Route.playlist(list.id)) {
                    VStack(alignment: .leading, spacing: 6) {
                        PlaylistArt(list: list, radius: 12)
                        Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(list.summary)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Play", systemImage: "play") { player.play(library.tracks(in: list), shuffle: false, list: list.id) }
                    if !(list.isLikedSongs && list.origin == .local) {
                        Button("Delete playlist", systemImage: "trash", role: .destructive) { deleting = list }
                    }
                }
            }
        }
        if lists.isEmpty { empty }
    }

    @ViewBuilder private func groups(_ all: [Library.Group], round: Bool) -> some View {
        let shown = all.filter { matches("\($0.name) \($0.artist)") && (!offlineOnly || $0.tracks.contains(where: \.isOffline)) }
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(shown) { group in
                NavigationLink(value: round ? Navigator.Route.artist(ArtistRef(name: group.name, songID: group.tracks.lazy.compactMap(\.appleID).first)) : .group(group)) {
                    CoverCard(track: group.tracks.first, title: group.name,
                              subtitle: round ? "\(group.tracks.count) \(group.tracks.count == 1 ? "song" : "songs")" : group.artist, isRound: round)
                }
                .buttonStyle(.plain)
            }
        }
        if shown.isEmpty { empty }
    }

    @ViewBuilder private var songs: some View {
        let tracks = library.tracks.filter { matches("\($0.title) \($0.artist) \($0.album)") && (!offlineOnly || $0.isOffline) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if tracks.isEmpty { empty } else {
            PlayButtons(tracks: tracks)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track) { player.play(tracks, startingAt: index) }
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView(offlineOnly ? "Nothing offline here" : "Nothing here yet", systemImage: "music.note",
                               description: Text(offlineOnly ? "Open a playlist and choose Save offline." : "Tap + to import music."))
            .padding(.top, 40)
    }
}

/// The songs of one album in the library.
struct GroupView: View {
    @Environment(Player.self) private var player
    let group: Library.Group

    var body: some View {
        List {
            CollectionHeader(title: group.name, subtitle: group.artist, tracks: group.tracks, artist: ArtistRef(name: group.artist, songID: group.tracks.first?.appleID)) {
                ArtView(track: group.tracks.first, size: 200, radius: 16)
            }
            ForEach(Array(group.tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track) { player.play(group.tracks, startingAt: index) }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { ArtBackdrop(track: group.tracks.first, reach: .center) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Start a mix from this", systemImage: "sparkles") { player.startMix(seeds: Array(group.tracks.shuffled().prefix(20))) } }
    }
}

struct CollectionHeader<Cover: View>: View {
    @Environment(Navigator.self) private var navigator
    let title: String
    let subtitle: String
    let tracks: [Track]
    var list: UUID?
    /// Makes the line under the title open this artist.
    var artist: ArtistRef?
    @ViewBuilder let cover: Cover

    var body: some View {
        VStack(spacing: 14) {
            cover.shadow(color: .black.opacity(0.4), radius: 20, y: 10)
            VStack(spacing: 2) {
                Text(title).font(.title.bold()).multilineTextAlignment(.center)
                if let artist {
                    Button { navigator.open(.artist(artist)) } label: {
                        HStack(spacing: 4) { Text(subtitle); Image(systemName: "chevron.right").font(.caption2.bold()) }.frame(minHeight: 32).contentShape(.rect)
                    }
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                } else { Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.7)) }
            }
            PlayButtons(tracks: tracks, list: list)
        }
        .frame(maxWidth: .infinity).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

struct PlaylistView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let id: UUID
    @State private var isSaving = false
    @State private var offlineNote: String?
    @State private var filter = ""
    @AppStorage("playlistOrder") private var order = Order.list
    private enum Order: String, CaseIterable { case list = "Playlist order", title = "Title", artist = "Artist" }

    private func arranged(_ tracks: [Track]) -> [Track] {
        let shown = filter.isEmpty ? tracks : tracks.filter { "\($0.title) \($0.artist) \($0.album)".localizedCaseInsensitiveContains(filter) }
        switch order {
        case .list: return shown
        case .title: return shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return shown.sorted { ($0.artist.lowercased(), $0.album.lowercased(), $0.trackNumber ?? 999) < ($1.artist.lowercased(), $1.album.lowercased(), $1.trackNumber ?? 999) }
        }
    }

    var body: some View {
        if let list = library.playlist(id) {
            let tracks = library.tracks(in: list), shown = arranged(tracks)
            List {
                CollectionHeader(title: list.name, subtitle: summary(tracks), tracks: shown, list: id) { PlaylistArt(list: list, size: 200, radius: 16) }
                ForEach(Array(shown.enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track) { player.play(shown, startingAt: index, list: id) }
                        .listRowBackground(Color.clear)
                }
                if !list.missing.isEmpty, filter.isEmpty {
                    Section(list.missing.allSatisfy { $0.notFound == true } ? "Not on Apple Music" : "Waiting to be looked up") {
                        ForEach(list.missing) { entry in
                            VStack(alignment: .leading) {
                                Text(entry.reference.title)
                                Text(entry.reference.artist).font(.subheadline)
                            }
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .background { ArtBackdrop(track: tracks.first, reach: .center) }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, prompt: "Find in \(list.name)")
            .toolbar {
                Menu("More", systemImage: "ellipsis") {
                    Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Button("Save offline", systemImage: "arrow.down.circle") { saveOffline(tracks, list) }
                        .disabled(isSaving || tracks.allSatisfy(\.isOffline))
                    Button("Start a mix from this", systemImage: "sparkles") { player.startMix(seeds: Array(tracks.shuffled().prefix(20))) }
                        .disabled(tracks.isEmpty)
                }
            }
            .alert("Save offline", isPresented: Binding { offlineNote != nil } set: { if !$0 { offlineNote = nil } }) {
                Button("Open Music") { UIApplication.shared.open(URL(string: "music://")!) }
                Button("Later", role: .cancel) {}
            } message: { Text(offlineNote ?? "") }
            .task { await AppleMusic.refreshDownloads(in: library) }
        }
    }

    private func summary(_ tracks: [Track]) -> String {
        let minutes = Int(tracks.reduce(0) { $0 + $1.duration } / 60)
        return "\(tracks.count.formatted()) songs, " + (minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr \(minutes % 60) min")
    }

    private func saveOffline(_ tracks: [Track], _ list: Playlist) {
        let name = list.name
        isSaving = true
        Task {
            do {
                // Playlists that came from Apple Music are already there.
                if list.appleID == nil {
                    let id = try await AppleMusic.sendToMusicApp(tracks.filter { $0.localFile == nil }, name: name)
                    library.updatePlaylist(list.id) { if !$0.isLikedSongs { $0.appleID = id } }
                }
                offlineNote = "\(name) is in Apple's Music app. Open it there and tap the download arrow once. The songs then play here without a connection."
            } catch { offlineNote = AppleMusic.explain(error) }
            isSaving = false
        }
    }
}

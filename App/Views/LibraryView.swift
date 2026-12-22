import MusicCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(Importer.self) private var importer
    @State private var showsImport = false
    @State private var asksName = false
    @State private var newName = ""

    var body: some View {
        List {
            if importer.isRunning {
                ProgressView(value: Double(importer.done), total: Double(max(importer.total, 1))) {
                    Text("Finding songs: \(importer.done) of \(importer.total)")
                }
            }
            Section {
                NavigationLink { SongsView(title: "Songs", offlineOnly: false) } label: { Label("Songs", systemImage: "music.note") }
                NavigationLink { SongsView(title: "Offline", offlineOnly: true) } label: { Label("Offline", systemImage: "arrow.down.circle") }
            }
            Section("Playlists") {
                ForEach(library.playlists) { list in
                    NavigationLink { PlaylistView(id: list.id) } label: {
                        HStack(spacing: 12) {
                            if list.isLikedSongs {
                                Image(systemName: "heart.fill").font(.title3).foregroundStyle(.white).frame(width: 52, height: 52)
                                    .background(Color.accentColor.gradient, in: .rect(cornerRadius: 8))
                            } else { ArtView(track: library.tracks(in: list).first, size: 52) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(list.name).font(.headline)
                                Text(list.missing.isEmpty ? "\(list.entries.count) songs" : "\(list.entries.count) songs, \(list.missing.count) not found")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { library.playlists[$0] }.filter { !($0.isLikedSongs && $0.origin == .local) }.map(\.id)
                    ids.forEach(library.removePlaylist)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Library")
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
    }
}

struct SongsView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let title: String
    let offlineOnly: Bool
    @State private var filter = ""

    private var tracks: [Track] {
        library.tracks
            .filter { !offlineOnly || $0.isOffline }
            .filter { filter.isEmpty || "\($0.title) \($0.artist) \($0.album)".localizedCaseInsensitiveContains(filter) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let tracks = tracks
        List {
            PlayButtons(tracks: tracks).listRowSeparator(.hidden)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track) { player.setShuffle(false); player.play(tracks, startingAt: index) }
            }
        }
        .listStyle(.plain)
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView(offlineOnly ? "Nothing offline yet" : "No songs", systemImage: "music.note",
                                       description: Text(offlineOnly ? "Open a playlist and choose Save offline." : "Import music to get started."))
            }
        }
        .searchable(text: $filter, prompt: "Filter songs")
        .navigationTitle(title)
        .task { await AppleMusic.refreshDownloads(in: library) }
    }
}

struct PlaylistView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let id: UUID
    @State private var isSaving = false
    @State private var offlineNote: String?

    var body: some View {
        if let list = library.playlist(id) {
            let tracks = library.tracks(in: list)
            List {
                VStack(spacing: 14) {
                    ArtView(track: tracks.first, size: 180, radius: 16).shadow(radius: 16, y: 8)
                    Text(list.name).font(.title.bold()).multilineTextAlignment(.center)
                    PlayButtons(tracks: tracks)
                }
                .frame(maxWidth: .infinity).listRowSeparator(.hidden)
                ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track) { player.setShuffle(false); player.play(tracks, startingAt: index) }
                }
                if !list.missing.isEmpty {
                    Section("Not found yet") {
                        ForEach(list.missing) { entry in
                            VStack(alignment: .leading) {
                                Text(entry.reference.title)
                                Text(entry.reference.artist).font(.subheadline)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu("More", systemImage: "ellipsis") {
                    Button("Save offline", systemImage: "arrow.down.circle") { saveOffline(tracks, name: list.name) }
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

    private func saveOffline(_ tracks: [Track], name: String) {
        isSaving = true
        Task {
            do {
                try await AppleMusic.sendToMusicApp(tracks.filter { $0.localFile == nil }, name: name)
                offlineNote = "\(name) is now in Apple's Music app. Open it there and tap the download arrow once. The songs then play here without a connection."
            } catch { offlineNote = error.localizedDescription }
            isSaving = false
        }
    }
}

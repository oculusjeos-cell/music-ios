import MusicCore
import SwiftUI
import UniformTypeIdentifiers

/// The user's most played songs and artists, over three stretches of time.
struct StatsView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(TasteStore.self) private var taste
    @AppStorage("statsRange") private var rangeName = ListeningProfile.Range.month.rawValue
    @State private var showsSources = false
    @State private var showsAll = false

    var body: some View {
        let range = ListeningProfile.Range(rawValue: rangeName) ?? .month
        let period = taste.profile[range]
        let songs = Array(period.songs.prefix(showsAll ? 200 : 20))
        let playable = songs.compactMap { taste.track(for: $0) }
        List {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Time", selection: $rangeName) { ForEach(ListeningProfile.Range.allCases, id: \.rawValue) { Text($0.rawValue) } }
                    .pickerStyle(.segmented)
                if period.seconds > 0 || period.plays > 0 {
                    HStack(spacing: 12) {
                        if period.seconds > 0 { number(Int(period.seconds / 60).formatted(), "minutes") }
                        if period.plays > 0 { number(period.plays.formatted(), "plays") }
                    }
                }
                if !period.artists.isEmpty { artists(period) }
                if !songs.isEmpty {
                    Text("Top songs").font(.title2.bold())
                    PlayButtons(tracks: playable)
                }
            }
            .listRowSeparator(.hidden).listRowBackground(Color.clear)

            ForEach(Array(songs.enumerated()), id: \.element.key) { index, song in
                row(index + 1, song, counts: !period.isRankOnly, among: playable).listRowBackground(Color.clear)
            }
            if !showsAll, period.songs.count > 20 {
                Button("Show more") { showsAll = true }.frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .overlay {
            if period.isEmpty {
                if taste.isBusy { ProgressView() } else {
                    ContentUnavailableView("Nothing here yet", systemImage: "chart.bar", description: Text("No listening is known for this time."))
                }
            }
        }
        .navigationTitle("Your stats")
        .toolbar {
            Menu("More", systemImage: "ellipsis") {
                if playable.count > 1 {
                    Button("Save as playlist", systemImage: "text.badge.plus") {
                        let list = library.addPlaylist(Playlist(name: "Top songs, \(range.rawValue.lowercased())"))
                        for track in playable { library.update(track.id) { $0.inLibrary = true }; library.append(track, to: list.id) }
                    }
                }
                Button("Listening history", systemImage: "arrow.triangle.2.circlepath") { showsSources = true }
            }
        }
        .sheet(isPresented: $showsSources) { NavigationStack { TasteSourcesView() } }
        .refreshable { await taste.refreshIfNeeded(now: true) }
    }

    private func number(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(name).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.1), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func artists(_ period: ListeningProfile.Period) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Top artists").font(.title2.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(period.artists.prefix(20).enumerated()), id: \.element.name) { index, artist in
                        let own = library.artists.first { $0.name.caseInsensitiveCompare(artist.name) == .orderedSame }
                        let cover = own?.tracks.first ?? period.songs.first { $0.artist == artist.name }.flatMap { taste.track(for: $0) }
                        let card = CoverCard(track: cover ?? Track(title: artist.name, artist: artist.name), title: "\(index + 1). \(artist.name)",
                                             subtitle: period.isRankOnly ? "" : "\(Int(artist.plays).formatted()) plays", isRound: true).frame(width: 110)
                        NavigationLink(value: Navigator.Route.artist(ArtistRef(name: artist.name, songID: cover?.appleID))) { card }.buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden).scrollClipDisabled()
        }
    }

    @ViewBuilder private func row(_ place: Int, _ song: ListeningProfile.Song, counts: Bool, among playable: [Track]) -> some View {
        let plays = counts ? ", \(Int(song.plays).formatted()) \(Int(song.plays) == 1 ? "play" : "plays")" : ""
        HStack(spacing: 10) {
            Text("\(place)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30)
            if let track = taste.track(for: song) {
                TrackRow(track: track, note: song.artist + plays) { player.play(playable, startingAt: playable.firstIndex { $0.id == track.id } ?? 0) }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).lineLimit(1)
                    Text(song.artist + plays).font(.subheadline).lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// Where the app learns the user's taste from.
struct TasteSourcesView: View {
    @Environment(TasteStore.self) private var taste
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var showsPicker = false

    var body: some View {
        Form {
            if let message = taste.message { Section { Text(message) } }
            Section {
                TextField("stats.fm username or link", text: $name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                    .onSubmit { connect() }
                    .accessibilityIdentifier("statsName")
                Button { connect() } label: {
                    HStack {
                        Text(taste.username == nil ? "Connect" : "Update now").fontWeight(.semibold)
                        Spacer()
                        if taste.isBusy { ProgressView() }
                    }
                }
                .disabled(name.isEmpty || taste.isBusy)
            } header: { Text("stats.fm") } footer: {
                Text("Uses the songs, artists and minutes stats.fm already counts for you. Your profile must be public there. No password needed.")
            }
            Section {
                Button("Choose Spotify's file") { showsPicker = true }.disabled(taste.isBusy)
            } header: { Text("Spotify's report") } footer: {
                Text(taste.hasFile ? "Your listening history is in. Choosing a newer file replaces it."
                     : "Pick the zip Spotify emails you after you ask for your extended streaming history. It stays on this phone.")
            }
            if taste.isConnected {
                Section { Button("Remove listening history", role: .destructive) { taste.disconnect(); name = "" } }
            }
        }
        .navigationTitle("Listening history")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .onAppear { name = taste.username ?? "" }
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: [.zip, .json], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await taste.addFiles(urls) } }
        }
    }

    private func connect() { Task { await taste.connect(name) } }
}
